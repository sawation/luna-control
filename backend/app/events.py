from datetime import timedelta
from typing import Protocol

import sqlalchemy as sa

from . import db

EVENT_TYPES = {
    "message.created", "task.submitted", "task.deadline_reached",
    "daily_tasks.requested", "daily_summary.requested", "weekly_summary.requested",
}


class EventAdapter(Protocol):
    name: str

    def deliver(self, conn, event: dict) -> None: ...


class MockEventAdapter:
    name = "mock"

    def deliver(self, conn, event):
        exists = db.one(conn, sa.select(db.notifications).where(
            db.notifications.c.event_id == event["id"], db.notifications.c.adapter == self.name))
        if not exists:
            db.insert(conn, db.notifications, user_id=event["user_id"], event_id=event["id"],
                      adapter=self.name, created_at=db.now())


def enqueue(conn, user_id, event_type, resource_id, key, *, delay=0, payload=None):
    existing = db.one(conn, sa.select(db.events).where(
        db.events.c.user_id == user_id, db.events.c.idempotency_key == key))
    if existing:
        return existing
    timestamp = db.now()
    return db.insert(conn, db.events, user_id=user_id, event_type=event_type, resource_id=resource_id,
                     idempotency_key=key, status="pending", retry_count=0, created_at=timestamp,
                     available_at=timestamp + timedelta(seconds=delay), processed_at=None,
                     error_message="", payload=payload or {})


def message_event(conn, user_id, message_id, window):
    recent = None
    if window > 0:
        recent = db.one(conn, sa.select(db.events).where(
            db.events.c.user_id == user_id, db.events.c.event_type == "message.created",
            db.events.c.status == "pending", db.events.c.available_at > db.now(),
        ).order_by(db.events.c.created_at.desc()).limit(1).with_for_update())
    if recent:
        ids = [*recent["payload"]["message_ids"], message_id]
        conn.execute(db.events.update().where(db.events.c.id == recent["id"]).values(payload={"message_ids": ids}))
        return
    enqueue(conn, user_id, "message.created", message_id, f"message:{message_id}",
            delay=window, payload={"message_ids": [message_id]})


class EventDispatcher:
    def __init__(self, engine, adapter: EventAdapter | None = None):
        self.engine = engine
        self.adapter = adapter or MockEventAdapter()

    def queue_overdue(self):
        with db.transaction(self.engine, write=True) as conn:
            existing = sa.select(db.events.c.id).where(
                db.events.c.event_type == "task.deadline_reached", db.events.c.resource_id == db.tasks.c.id).exists()
            due = db.many(conn, sa.select(db.tasks).where(
                db.tasks.c.deadline <= db.now(), db.tasks.c.status.in_(["pending", "revision"]),
                ~existing).limit(50).with_for_update(skip_locked=True))
            for task in due:
                enqueue(conn, task["user_id"], "task.deadline_reached", task["id"], f"deadline:{task['id']}")

    def next_event(self):
        with db.transaction(self.engine, write=True) as conn:
            timestamp = db.now()
            midnight = timestamp.replace(hour=0, minute=0, second=0, microsecond=0)
            consumed = sa.select(sa.func.count()).select_from(db.notifications).where(
                db.notifications.c.user_id == db.events.c.user_id,
                db.notifications.c.created_at >= midnight,
            ).correlate(db.events).scalar_subquery()
            running = db.events.join(db.settings, db.events.c.user_id == db.settings.c.user_id)
            priority = sa.case((db.events.c.event_type == "task.deadline_reached", 0),
                               (db.events.c.event_type == "task.submitted", 1), else_=2)
            event = db.one(conn, sa.select(db.events).select_from(running).where(
                db.events.c.status == "pending", db.events.c.available_at <= timestamp,
                sa.func.coalesce(db.settings.c.data["events_paused"].as_boolean(), False).is_(False),
                consumed < sa.func.coalesce(db.settings.c.data["daily_event_limit"].as_integer(), 100),
            ).order_by(priority, db.events.c.created_at).limit(1).with_for_update(skip_locked=True, of=db.events))
            if not event:
                return None
            try:
                with conn.begin_nested():
                    self.adapter.deliver(conn, event)
                values = {"status": "completed", "processed_at": timestamp, "error_message": ""}
            except Exception as exc:
                retries = event["retry_count"] + 1
                values = {"status": "failed" if retries >= 5 else "pending", "retry_count": retries,
                          "available_at": timestamp + timedelta(seconds=2 ** retries),
                          "error_message": type(exc).__name__,
                          "processed_at": timestamp if retries >= 5 else None}
            conn.execute(db.events.update().where(db.events.c.id == event["id"]).values(**values))
            return event["user_id"]
