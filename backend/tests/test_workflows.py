from datetime import timedelta
from io import BytesIO

from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from PIL import Image
import pytest
import sqlalchemy as sa

from backend.app import db
from backend.app.events import EventDispatcher
from backend.app.main import create_app

PASSWORD = "separate-test-password"


@pytest.fixture
def app(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "DATA_DIR", tmp_path)
    monkeypatch.setenv("LUNA_DATABASE_URL", f"sqlite:///{(tmp_path / 'test.sqlite').as_posix()}")
    monkeypatch.setenv("LUNA_JWT_SECRET", "local-test-value-with-at-least-32-bytes")
    monkeypatch.delenv("LUNA_S3_BUCKET", raising=False)
    command.upgrade(Config("backend/alembic.ini"), "head")
    return create_app(run_dispatcher=False)


@pytest.fixture
def client(app):
    with TestClient(app) as running:
        yield running


def register(client, name):
    response = client.post("/api/auth/register", json={"email": f"{name}@test.invalid", "password": PASSWORD})
    assert response.status_code == 201, response.text
    return response.json()


def headers(session):
    return {"Authorization": f"Bearer {session['access_token']}"}


def post(client, path, token, body):
    response = client.post("/api" + path, headers=headers(token), json=body)
    assert response.is_success, response.text
    return response.json() if response.content else None


def get(client, path, token):
    response = client.get("/api" + path, headers=headers(token))
    assert response.is_success, response.text
    return response.json()


def test_message_board_events_and_websocket(client, app):
    user = register(client, "reader")
    stranger = register(client, "stranger")
    assert client.get("/api/admin/board").status_code == 401
    with client.websocket_connect("/api/live") as socket:
        socket.send_json({"access_token": user["access_token"]})
        assert socket.receive_json() == {"type": "ready"}
        item = post(client, "/messages", user, {"body": "学习记录", "request_key": "message-flow-1"})
        assert socket.receive_json() == {"type": "changed"}
        retry = post(client, "/messages", user, {"body": "学习记录", "request_key": "message-flow-1"})
        assert retry["id"] == item["id"]
        second = post(client, "/messages", user, {"body": "补充记录", "request_key": "message-flow-2"})
    board = get(client, "/admin/board", user)
    assert {row["id"] for row in board["pending"]} == {item["id"], second["id"]}
    assert not get(client, "/admin/board", stranger)["messages"]
    event, = get(client, "/admin/events", user)
    assert event["event_type"] == "message.created"
    assert event["payload"]["message_ids"] == [item["id"], second["id"]]
    worker = EventDispatcher(app.state.engine)
    assert worker.next_event() is None
    with db.transaction(app.state.engine, write=True) as conn:
        conn.execute(db.events.update().values(available_at=db.now() - timedelta(seconds=1)))
    assert worker.next_event() == user["user_id"]
    assert worker.next_event() is None
    delivered, = get(client, "/admin/events", user)
    assert delivered["status"] == "completed" and delivered["adapter"] == "mock"
    simulated = post(client, f"/admin/mock-replies/{item['id']}", user, {})
    assert simulated["sender"] == "mock"
    assert len(get(client, "/admin/board", user)["pending"]) == 2
    with client.websocket_connect("/api/live") as socket:
        socket.send_json({"access_token": user["access_token"]})
        assert socket.receive_json()["type"] == "ready"
        reply = post(client, "/admin/replies", user, {"body": "已收到", "request_key": "operator-reply-1"})
        assert socket.receive_json()["type"] == "changed"
    assert get(client, "/messages", user)["items"][0]["id"] == reply["id"]
    assert get(client, "/admin/board", user)["pending"] == []
    assert get(client, "/dashboard", user)["unread"] == 2
    post(client, "/messages/read", user, {})
    assert get(client, "/dashboard", user)["unread"] == 0


def test_tasks_review_points_and_timer_restart(client, app):
    user = register(client, "operator")
    stranger = register(client, "other")
    task = post(client, "/admin/tasks", user, {"title": "N1 单词", "category": "日语学习", "points": 11})
    edit = client.put(f"/api/tasks/{task['id']}", headers=headers(user), json={
        "title": "N1 单词复习", "category": "日语学习", "points": 11})
    assert edit.status_code == 200, edit.text
    task_url = f"/tasks/{task['id']}/submissions"
    response = client.post("/api" + task_url, headers=headers(stranger), json={"body": "other"})
    assert response.status_code == 404
    submitted = post(client, task_url, user, {"body": "复习完毕"})
    assert get(client, "/admin/submissions", user)[0]["can_review"]
    review_path = f"/admin/submissions/{submitted['id']}/review"
    review = post(client, review_path, user, {"approved": True, "note": "通过"})
    retry = post(client, review_path, user, {"approved": True, "note": "通过"})
    assert review["id"] == retry["id"]
    assert get(client, "/dashboard", user)["points"] == 11
    assert get(client, "/tasks", user)[0]["status"] == "completed"
    assert len(get(client, "/history", user)["points"]) == 1
    timer = post(client, "/timers", user, {"minutes": 25})
    assert client.post("/api/timers", headers=headers(user), json={"minutes": 15}).status_code == 409
    with TestClient(create_app(run_dispatcher=False)) as restarted:
        assert get(restarted, "/dashboard", user)["timer"]["id"] == timer["id"]
        stopped = post(restarted, f"/timers/{timer['id']}/stop", user, {})
        assert not stopped["active"]
        assert get(restarted, "/dashboard", user)["timer"] is None


def test_private_image_persona_and_device_log(client):
    user = register(client, "media")
    stranger = register(client, "guest")
    exif = Image.Exif()
    exif[270] = "metadata to strip"
    data = BytesIO()
    Image.new("RGB", (24, 12), "teal").save(data, "JPEG", exif=exif)
    upload = client.post("/api/attachments", headers=headers(user),
                         files={"file": ("proof.jpg", data.getvalue(), "image/jpeg")})
    assert upload.status_code == 201, upload.text
    image = upload.json()
    stolen = client.post("/api/messages", headers=headers(stranger),
                         json={"attachment_id": image["id"], "request_key": "image-stolen"})
    assert stolen.status_code == 404
    response = client.put("/api/persona", headers=headers(user),
                          json={"name": "Luna Beta", "description": "温和提醒", "avatar_id": image["id"]})
    assert response.status_code == 200
    assert get(client, "/persona", user)["name"] == "Luna Beta"
    picture = client.get(image["url"])
    assert picture.status_code == 200
    assert not Image.open(BytesIO(picture.content)).getexif()
    logged = {"name": "模拟锁盒", "mode": "simulated", "client_key": "demo-lockbox", "battery": 78}
    post(client, "/devices/actions", user, {**logged, "action": "connected"})
    post(client, "/devices/actions", user, {**logged, "action": "disconnected"})
    devices = get(client, "/devices", user)
    assert len(devices["items"]) == 1 and len(devices["logs"]) == 2
    assert devices["items"][0]["mode"] == "simulated"
    assert not get(client, "/devices", stranger)["logs"]
    assert client.delete("/api/attachments/" + image["id"], headers=headers(user)).status_code == 204
    assert client.get(image["url"]).status_code == 404
    assert get(client, "/persona", user).get("avatar_id") is None


def test_refresh_rotation_and_event_pause(client, app):
    user = register(client, "session")
    refreshed = client.post("/api/auth/refresh", json={"refresh_token": user["refresh_token"]})
    assert refreshed.status_code == 200
    assert client.post("/api/auth/refresh", json={"refresh_token": user["refresh_token"]}).status_code == 401
    user = refreshed.json()
    pause = client.put("/api/settings", headers=headers(user), json={"events_paused": True, "merge_seconds": 0})
    assert pause.status_code == 200
    post(client, "/messages", user, {"body": "pause test", "request_key": "pause-test-1"})
    worker = EventDispatcher(app.state.engine)
    assert worker.next_event() is None
    resume = client.put("/api/settings", headers=headers(user), json={"events_paused": False, "merge_seconds": 0})
    assert resume.status_code == 200
    assert worker.next_event() == user["user_id"]
    post(client, "/auth/logout", user, {})
    assert client.get("/api/settings", headers=headers(user)).status_code == 401


def test_account_export_delete_and_deadline(client, app):
    user = register(client, "export")
    task = post(client, "/tasks", user, {"title": "Past deadline", "deadline": "2020-05-12T16:00:00Z"})
    worker = EventDispatcher(app.state.engine)
    worker.queue_overdue()
    worker.queue_overdue()
    assert worker.next_event() == user["user_id"]
    records = get(client, "/admin/events", user)
    assert [row["resource_id"] for row in records] == [task["id"]]
    assert get(client, "/account/export", user)["tasks"][0]["id"] == task["id"]
    response = client.request("DELETE", "/api/account", headers=headers(user), json={"password": PASSWORD})
    assert response.status_code == 204
    assert client.get("/api/tasks", headers=headers(user)).status_code == 401
    with db.transaction(app.state.engine) as conn:
        assert conn.scalar(sa.select(sa.func.count()).select_from(db.events)) == 0
