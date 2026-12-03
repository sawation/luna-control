from datetime import timedelta

from fastapi import APIRouter, Depends, HTTPException, Query, Request
import sqlalchemy as sa

from . import db, events, media, schemas as s
from .providers import MockProvider
from .security import Account, account, password_hash

router = APIRouter()
auth_dep = Depends(account)


def list_owned(table, uid):
    return sa.select(table).where(table.c.user_id == uid)


def get_owned(conn, table, uid, object_id):
    row = db.owned(conn, table, uid, object_id)
    if row is None:
        raise HTTPException(404, "记录不存在")
    return row


def get_data(conn, table, uid):
    return db.one(conn, list_owned(table, uid))["data"]


def audit(conn, uid, action, resource_id):
    db.insert(conn, db.audit, user_id=uid, action=action, resource_id=resource_id, created_at=db.now())


def add_message(conn, uid, sender, body, request_key, *, kind="text", attachment_id=None):
    existing = db.one(conn, list_owned(db.messages, uid).where(db.messages.c.request_key == request_key))
    if existing:
        if existing["sender"] != sender:
            raise HTTPException(409, "消息标识已被使用")
        return existing, False
    image = media.attachable(conn, uid, attachment_id) if attachment_id else None
    conversation = db.one(conn, list_owned(db.conversations, uid))
    row = db.insert(conn, db.messages, user_id=uid, conversation_id=conversation["id"],
                    sender=sender, kind="image" if image else kind, body=body.strip(),
                    request_key=request_key, retracted=False, created_at=db.now())
    if image:
        conn.execute(db.attachments.update().where(
            db.attachments.c.id == attachment_id).values(message_id=row["id"]))
    if sender == "user":
        settings = get_data(conn, db.settings, uid)
        events.message_event(conn, uid, row["id"], settings.get("merge_seconds", 5))
    return row, True


def message_view(row, images):
    output = dict(row)
    image = images.get(row["id"])
    if row["retracted"]:
        output["body"] = ""
    if image and not row["retracted"]:
        output["attachment_id"] = image
        output["image_url"] = media.image_link(image)
    return output


def message_page(conn, uid, limit, before=None):
    statement = list_owned(db.messages, uid)
    if before:
        cursor = get_owned(conn, db.messages, uid, before)
        statement = statement.where(sa.or_(
            db.messages.c.created_at < cursor["created_at"],
            sa.and_(db.messages.c.created_at == cursor["created_at"], db.messages.c.id < before)))
    rows = db.many(conn, statement.order_by(db.messages.c.created_at.desc(), db.messages.c.id.desc()).limit(limit + 1))
    page = rows[:limit]
    images = {row["message_id"]: row["id"] for row in db.many(
        conn, list_owned(db.attachments, uid).where(db.attachments.c.message_id.in_([r["id"] for r in page])))}
    return {"items": [message_view(row, images) for row in page],
            "next": page[-1]["id"] if len(rows) > limit else None}


@router.get("/messages")
def messages(request: Request, before: str | None = None, limit: int = Query(30, ge=1, le=100),
             auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        return message_page(conn, auth.id, limit, before)


@router.post("/messages", status_code=201)
@router.post("/admin/replies", status_code=201)
def send_message(body: s.MessageInput, request: Request, auth: Account = auth_dep):
    if not body.body.strip() and not body.attachment_id:
        raise HTTPException(422, "请输入消息或选择图片")
    sender = "operator" if "/admin/" in request.url.path else "user"
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        row, created = add_message(conn, auth.id, sender, body.body, body.request_key,
                                   attachment_id=body.attachment_id)
        if created:
            audit(conn, auth.id, f"message.{sender}", row["id"])
    request.app.state.hub.signal(auth.id)
    return row


@router.post("/messages/read", status_code=204)
def mark_read(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        values = get_data(conn, db.settings, auth.id)
        values["read_at"] = db.now().isoformat()
        conn.execute(db.settings.update().where(db.settings.c.user_id == auth.id).values(data=values))


@router.post("/messages/{message_id}/retract")
def retract(message_id: str, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        message = get_owned(conn, db.messages, auth.id, message_id)
        if message["sender"] != "user":
            raise HTTPException(403, "仅可撤回本人发送的消息")
        conn.execute(db.messages.update().where(db.messages.c.id == message_id).values(retracted=True, body=""))
    request.app.state.hub.signal(auth.id)
    return {"id": message_id, "retracted": True}


@router.post("/admin/mock-replies/{message_id}", status_code=201)
def mock_reply(message_id: str, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        if not get_data(conn, db.settings, auth.id).get("mock_enabled", True):
            raise HTTPException(409, "模拟回复已停用")
        source = get_owned(conn, db.messages, auth.id, message_id)
        if source["sender"] != "user" or source["retracted"]:
            raise HTTPException(409, "请选择一条有效的用户消息")
        row, created = add_message(conn, auth.id, "mock", MockProvider().reply(source["body"]), f"mock:{message_id}")
        if created:
            audit(conn, auth.id, "message.mock", row["id"])
    request.app.state.hub.signal(auth.id)
    return row


@router.get("/tasks")
def tasks(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        return db.many(conn, list_owned(db.tasks, auth.id).order_by(db.tasks.c.created_at.desc()))


@router.post("/tasks", status_code=201)
@router.post("/admin/tasks", status_code=201)
def create_task(body: s.TaskInput, request: Request, auth: Account = auth_dep):
    if not body.title.strip():
        raise HTTPException(422, "请输入任务标题")
    values = body.model_dump()
    values.update(title=body.title.strip(), deadline=db.utc(body.deadline))
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        row = db.insert(conn, db.tasks, user_id=auth.id, **values, status="pending", created_at=db.now())
        audit(conn, auth.id, "task.created", row["id"])
        if "/admin/" in request.url.path:
            add_message(conn, auth.id, "operator", row["title"], f"task:{row['id']}", kind="task")
    request.app.state.hub.signal(auth.id)
    return row


@router.put("/tasks/{task_id}")
def edit_task(task_id: str, body: s.TaskInput, request: Request, auth: Account = auth_dep):
    if not body.title.strip():
        raise HTTPException(422, "请输入任务标题")
    values = body.model_dump()
    values.update(title=body.title.strip(), deadline=db.utc(body.deadline))
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        task = get_owned(conn, db.tasks, auth.id, task_id)
        if task["status"] not in ("pending", "paused", "revision"):
            raise HTTPException(409, "当前任务状态不能编辑")
        conn.execute(db.tasks.update().where(db.tasks.c.id == task_id).values(**values))
        audit(conn, auth.id, "task.edited", task_id)
    request.app.state.hub.signal(auth.id)
    return {**task, **values}


@router.patch("/tasks/{task_id}/status")
def task_status(task_id: str, body: s.TaskStatus, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        row = get_owned(conn, db.tasks, auth.id, task_id)
        if row["status"] == "completed" or (row["status"] == "reviewing" and body.status == "pending"):
            raise HTTPException(409, "此状态无法修改")
        conn.execute(db.tasks.update().where(db.tasks.c.id == task_id).values(status=body.status))
    request.app.state.hub.signal(auth.id)
    return {**row, "status": body.status}


@router.post("/tasks/{task_id}/submissions", status_code=201)
def submit_task(task_id: str, body: s.ProofInput, request: Request, auth: Account = auth_dep):
    if not body.body.strip() and not body.attachment_id:
        raise HTTPException(422, "请提供文字或图片证明")
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        task = get_owned(conn, db.tasks, auth.id, task_id)
        if task["status"] not in ("pending", "revision"):
            raise HTTPException(409, "当前任务状态不能提交")
        if body.attachment_id:
            media.attachable(conn, auth.id, body.attachment_id)
        row = db.insert(conn, db.submissions, user_id=auth.id, task_id=task_id,
                        body=body.body.strip(), attachment_id=body.attachment_id, created_at=db.now())
        conn.execute(db.tasks.update().where(db.tasks.c.id == task_id).values(status="reviewing"))
        events.enqueue(conn, auth.id, "task.submitted", row["id"], f"submission:{row['id']}")
    request.app.state.hub.signal(auth.id)
    return row


@router.get("/admin/submissions")
def submissions(request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine) as conn:
        rows = db.many(conn, list_owned(db.submissions, auth.id).order_by(db.submissions.c.created_at.desc()))
        tasks_by_id = {r["id"]: r for r in db.many(conn, list_owned(db.tasks, auth.id))}
        reviews_by_id = {r["submission_id"]: r for r in db.many(conn, list_owned(db.reviews, auth.id))}
    seen = set()
    for row in rows:
        task_id = row["task_id"]
        task = tasks_by_id[task_id]
        row["task_title"] = task["title"]
        row["review"] = reviews_by_id.get(row["id"])
        row["can_review"] = task_id not in seen and not row["review"] and task["status"] == "reviewing"
        seen.add(task_id)
        if row["attachment_id"]:
            row["image_url"] = media.image_link(row["attachment_id"])
    return rows


@router.post("/admin/submissions/{submission_id}/review")
def review(submission_id: str, body: s.ReviewInput, request: Request, auth: Account = auth_dep):
    uid = auth.id
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, uid)
        sub = get_owned(conn, db.submissions, uid, submission_id)
        existing = db.one(conn, list_owned(db.reviews, uid).where(db.reviews.c.submission_id == submission_id))
        if existing:
            if (existing["approved"], existing["note"]) != (body.approved, body.note.strip()):
                raise HTTPException(409, "这条提交已审核")
            return existing
        task = get_owned(conn, db.tasks, uid, sub["task_id"])
        latest = db.one(conn, list_owned(db.submissions, uid).where(
            db.submissions.c.task_id == task["id"]).order_by(db.submissions.c.created_at.desc()).limit(1))
        if task["status"] != "reviewing" or latest["id"] != submission_id:
            raise HTTPException(409, "这条提交已不在待审核状态")
        row = db.insert(conn, db.reviews, user_id=uid, submission_id=submission_id,
                        approved=body.approved, note=body.note.strip(), created_at=db.now())
        conn.execute(db.tasks.update().where(db.tasks.c.id == task["id"]).values(
            status="completed" if body.approved else "revision"))
        if body.approved and task["points"]:
            db.insert(conn, db.points, user_id=uid, delta=task["points"], reason=task["title"],
                      request_key=f"task:{task['id']}", created_at=db.now())
        result = "通过" if body.approved else "请补充证明"
        add_message(conn, uid, "operator", f"{task['title']} · {result}\n{body.note}".strip(),
                    f"review:{submission_id}", kind="task_review")
        audit(conn, uid, "task.review", submission_id)
    request.app.state.hub.signal(uid)
    return row


@router.post("/admin/points")
def adjust_points(body: s.PointsInput, request: Request, auth: Account = auth_dep):
    key = "admin:" + body.request_key[:58]
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        row = db.one(conn, list_owned(db.points, auth.id).where(db.points.c.request_key == key))
        if not row:
            row = db.insert(conn, db.points, user_id=auth.id, delta=body.delta, reason=body.reason,
                            request_key=key, created_at=db.now())
            audit(conn, auth.id, "points.adjust", row["id"])
    request.app.state.hub.signal(auth.id)
    return row


def timer_view(row):
    if row is None:
        return None
    end = min(db.utc(row["ends_at"]), db.utc(row["stopped_at"]) or db.now())
    return {**row, "active": row["stopped_at"] is None and db.utc(row["ends_at"]) > db.now(),
            "elapsed_seconds": max(0, int((end - db.utc(row["started_at"])).total_seconds()))}


def active_timer(conn, uid):
    return db.one(conn, list_owned(db.timers, uid).where(
        db.timers.c.stopped_at.is_(None), db.timers.c.ends_at > db.now()))


@router.post("/timers", status_code=201)
def start_timer(body: s.TimerInput, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        if active_timer(conn, auth.id):
            raise HTTPException(409, "已有进行中的计划")
        start = db.now()
        row = db.insert(conn, db.timers, user_id=auth.id, started_at=start, minutes=body.minutes,
                        ends_at=start + timedelta(minutes=body.minutes), stopped_at=None)
    request.app.state.hub.signal(auth.id)
    return timer_view(row)


@router.post("/timers/{timer_id}/stop")
def stop_timer(timer_id: str, request: Request, auth: Account = auth_dep):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        row = get_owned(conn, db.timers, auth.id, timer_id)
        if timer_view(row)["active"]:
            row["stopped_at"] = db.now()
            conn.execute(db.timers.update().where(db.timers.c.id == timer_id).values(stopped_at=row["stopped_at"]))
    request.app.state.hub.signal(auth.id)
    return timer_view(row)
