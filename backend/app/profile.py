from datetime import datetime, timedelta
import hmac
from typing import Literal

from fastapi import APIRouter, HTTPException, Request
import sqlalchemy as sa

from . import db, events, media, schemas as s
from .api import auth_dep, audit, get_data, get_owned, list_owned, message_page, timer_view, active_timer
from .security import Account, password_hash

router = APIRouter()


def persona_view(data):
    result = dict(data)
    for field in ("avatar", "background"):
        image = result.get(f"{field}_id")
        if image:
            result[f"{field}_url"] = media.image_link(image)
    return result


@router.get("/persona")
def persona(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        return persona_view(get_data(conn, db.personas, auth.id))


@router.put("/persona")
def update_persona(body: s.PersonaInput, request: Request, auth: Account = auth_dep):
    if not body.name.strip():
        raise HTTPException(422, "请输入 AI 名称")
    data = body.model_dump()
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        for key in ("avatar_id", "background_id"):
            if data[key]:
                media.attachable(conn, auth.id, data[key])
        conn.execute(db.personas.update().where(db.personas.c.user_id == auth.id).values(data=data))
    request.app.state.hub.signal(auth.id)
    return persona_view(data)


@router.get("/settings")
def settings(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        user = db.one(conn, sa.select(db.users.c.email).where(db.users.c.id == auth.id))
        return {**s.SettingsInput().model_dump(), **get_data(conn, db.settings, auth.id), **user}


@router.put("/settings")
def update_settings(body: s.SettingsInput, request: Request, auth: Account = auth_dep):
    data = body.model_dump()
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        old = get_data(conn, db.settings, auth.id)
        conn.execute(db.settings.update().where(db.settings.c.user_id == auth.id).values(data={**old, **data}))
    request.app.state.hub.signal(auth.id)
    return data


@router.get("/devices")
def devices(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        return {
            "items": db.many(conn, list_owned(db.devices, auth.id).order_by(db.devices.c.last_connected_at.desc())),
            "logs": db.many(conn, list_owned(db.device_logs, auth.id).order_by(db.device_logs.c.created_at.desc()).limit(100)),
        }


@router.post("/devices/actions", status_code=201)
def log_device(body: s.DeviceInput, request: Request, auth: Account = auth_dep):
    changes = {"name": body.name, "battery": body.battery}
    if body.action == "connected":
        changes["last_connected_at"] = db.now()
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        device = db.one(conn, list_owned(db.devices, auth.id).where(
            db.devices.c.client_key == body.client_key, db.devices.c.mode == body.mode))
        if device:
            conn.execute(db.devices.update().where(db.devices.c.id == device["id"]).values(**changes))
        else:
            device = db.insert(conn, db.devices, user_id=auth.id, client_key=body.client_key, mode=body.mode,
                               **({"last_connected_at": None} | changes))
        row = db.insert(conn, db.device_logs, user_id=auth.id, device_id=device["id"],
                        detail=body.name, action=body.action, created_at=db.now())
    request.app.state.hub.signal(auth.id)
    return row


@router.get("/admin/events")
def event_list(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        rows = db.many(conn, list_owned(db.events, auth.id).order_by(db.events.c.created_at.desc()).limit(100))
        receipts = db.many(conn, list_owned(db.notifications, auth.id).where(
            db.notifications.c.event_id.in_([item["id"] for item in rows])))
    sent = {row["event_id"]: row["adapter"] for row in receipts}
    return [{**row, "event_id": row["id"], "adapter": sent.get(row["id"])} for row in rows]


@router.post("/admin/events", status_code=201)
def request_event(body: s.EventRequest, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        return events.enqueue(conn, auth.id, body.event_type, auth.id, f"manual:{body.request_key}")


@router.post("/admin/events/{event_id}/retry")
def retry_event(event_id: str, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        event = get_owned(conn, db.events, auth.id, event_id)
        if event["status"] != "failed":
            raise HTTPException(409, "仅可重试失败的事件")
        conn.execute(db.events.update().where(db.events.c.id == event_id).values(
            status="pending", retry_count=0, available_at=db.now(), processed_at=None, error_message=""))
    request.app.state.hub.signal(auth.id)
    return {"status": "pending"}


@router.get("/dashboard")
def dashboard(request: Request, today: datetime | None = None, auth: Account = auth_dep):
    uid = auth.id
    timestamp = db.now()
    midnight = db.utc(today) if today else timestamp.replace(hour=0, minute=0, second=0, microsecond=0)
    with db.transaction(request.app.state.engine) as conn:
        config = get_data(conn, db.settings, uid)
        filters = list_owned(db.messages, uid).where(db.messages.c.sender != "user", db.messages.c.retracted.is_(False))
        latest = db.one(conn, filters.order_by(db.messages.c.created_at.desc()).limit(1))
        read_at = config.get("read_at")
        unread = len(db.many(conn, filters.where(db.messages.c.created_at > datetime.fromisoformat(read_at)) if read_at else filters))
        approved_times = conn.execute(sa.select(db.reviews.c.created_at).where(
            db.reviews.c.user_id == uid, db.reviews.c.approved.is_(True))).scalars().all()
        days = {int((db.utc(value) - midnight).total_seconds() // 86400) for value in approved_times}
        streak = 0
        relative = 0 if 0 in days else -1
        while relative - streak in days:
            streak += 1
        total = conn.scalar(sa.select(sa.func.sum(db.points.c.delta)).where(db.points.c.user_id == uid)) or 0
        latest_review = db.one(conn, list_owned(db.reviews, uid).order_by(db.reviews.c.created_at.desc()).limit(1))
        return {"persona": persona_view(get_data(conn, db.personas, uid)), "latest_message": latest,
                "timer": timer_view(active_timer(conn, uid)), "review": latest_review, "points": total,
                "completed_today": sum(midnight <= db.utc(value) < midnight + timedelta(days=1) for value in approved_times),
                "unread": unread if config.get("notifications_enabled", True) else 0, "streak": streak, "display_name": config.get("display_name", "Luna Control")}


@router.get("/history")
def history(request: Request, period: Literal["day", "week", "month"] = "week", since: datetime | None = None,
            auth: Account = auth_dep):
    default_days = {"day": 1, "week": 7, "month": 30}
    cutoff = db.utc(since) or (db.now() - timedelta(days=default_days[period]))
    tables = {"points": db.points, "tasks": db.tasks, "device_logs": db.device_logs, "reviews": db.reviews}
    with db.transaction(request.app.state.engine) as conn:
        output = {key: db.many(conn, list_owned(table, auth.id).where(
            table.c.created_at >= cutoff).order_by(table.c.created_at.desc())) for key, table in tables.items()}
        output["timers"] = [timer_view(entry) for entry in db.many(conn, list_owned(db.timers, auth.id).where(
            db.timers.c.started_at >= cutoff).order_by(db.timers.c.started_at.desc()))]
    return output


@router.get("/account/export")
def export(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        relations = (db.personas, db.settings, db.tasks, db.submissions, db.reviews, db.points,
                     db.timers, db.devices, db.device_logs, db.events)
        data = {relation.name: db.many(conn, list_owned(relation, auth.id)) for relation in relations}
        message_rows = db.many(conn, list_owned(db.messages, auth.id).order_by(db.messages.c.created_at))
        data["messages"] = [{**row, "body": "" if row["retracted"] else row["body"]} for row in message_rows]
        data["images"] = [{"id": item["id"], "message_id": item["message_id"], "url": media.image_link(item["id"])}
                          for item in db.many(conn, list_owned(db.attachments, auth.id))]
    return data


@router.delete("/account/chat", status_code=204)
def delete_chat(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        attached = db.many(conn, list_owned(db.attachments, auth.id).where(db.attachments.c.message_id.is_not(None)))
        conn.execute(db.messages.delete().where(db.messages.c.user_id == auth.id))
        conn.execute(db.events.delete().where(db.events.c.user_id == auth.id, db.events.c.event_type == "message.created"))
    for row in attached:
        request.app.state.storage.delete(row["object_key"])
    request.app.state.hub.signal(auth.id)


@router.delete("/account", status_code=204)
def delete_account(body: s.DeletionRequest, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        user = db.one(conn, sa.select(db.users).where(db.users.c.id == auth.id))
        expected = user["password_hash"]
        if not hmac.compare_digest(expected, password_hash(body.password, expected.split(":")[0])):
            raise HTTPException(403, "密码不正确")
        attached = db.many(conn, list_owned(db.attachments, auth.id))
        conn.execute(db.users.delete().where(db.users.c.id == auth.id))
    for row in attached:
        request.app.state.storage.delete(row["object_key"])


@router.get("/admin/board")
def board(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        persona_data = persona_view(get_data(conn, db.personas, auth.id))
        settings_data = get_data(conn, db.settings, auth.id)
        recent = message_page(conn, auth.id, 40)["items"]
        pending = []
        for row in recent:
            if row["sender"] == "operator" and row["kind"] in ("text", "image"):
                break
            if row["sender"] == "user" and not row["retracted"]:
                pending.append(row)
        return {"persona": persona_data, "messages": recent, "pending": pending,
                "mock_enabled": settings_data.get("mock_enabled", True),
                "points": conn.scalar(sa.select(sa.func.sum(db.points.c.delta)).where(db.points.c.user_id == auth.id)) or 0}
