from contextlib import contextmanager
from datetime import datetime, timezone
import os
from pathlib import Path
from uuid import uuid4

import sqlalchemy as sa

ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = Path(os.getenv("LUNA_DATA_DIR", ROOT / ".local"))
metadata = sa.MetaData()


def table(name, *columns):
    return sa.Table(name, metadata, *columns)


def field(name, kind, *constraints, **kwargs):
    return sa.Column(name, kind, *constraints, nullable=kwargs.pop("nullable", False), **kwargs)


def key():
    return field("id", sa.String(36), primary_key=True)


def owner():
    return field("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), index=True)


def reference(name, target, nullable=False):
    return field(name, sa.String(36), sa.ForeignKey(target + ".id", ondelete="CASCADE"), nullable=nullable)


def stamp(name="created_at", nullable=False):
    return field(name, sa.DateTime(timezone=True), nullable=nullable)


users = table("users", key(), field("email", sa.String(254), unique=True),
              field("password_hash", sa.Text), stamp())
sessions = table("auth_sessions", key(), owner(), field("refresh_hash", sa.String(64)), stamp("expires_at"))
settings = table("user_settings", key(), owner(), field("data", sa.JSON), sa.UniqueConstraint("user_id"))
personas = table("ai_personas", key(), owner(), field("data", sa.JSON), sa.UniqueConstraint("user_id"))
conversations = table("conversations", key(), owner(), stamp(), sa.UniqueConstraint("user_id"))
messages = table("messages", key(), owner(), reference("conversation_id", "conversations"),
                 field("sender", sa.String(16)), field("kind", sa.String(24)), field("body", sa.Text),
                 field("request_key", sa.String(64)), field("retracted", sa.Boolean), stamp(),
                 sa.UniqueConstraint("user_id", "request_key"))
attachments = table("message_attachments", key(), owner(), reference("message_id", "messages", True),
                    field("object_key", sa.String(128), unique=True), stamp())
tasks = table("tasks", key(), owner(), field("title", sa.String(180)), field("description", sa.Text),
              field("criteria", sa.Text), field("category", sa.String(40)), field("difficulty", sa.String(16)),
              field("status", sa.String(24)), field("points", sa.Integer), stamp("deadline", True), stamp())
submissions = table("task_submissions", key(), owner(), reference("task_id", "tasks"),
                    reference("attachment_id", "message_attachments", True), field("body", sa.Text), stamp())
reviews = table("task_reviews", key(), owner(), reference("submission_id", "task_submissions"),
                field("approved", sa.Boolean), field("note", sa.Text), stamp(),
                sa.UniqueConstraint("submission_id"))
points = table("points_ledger", key(), owner(), field("delta", sa.Integer),
               field("reason", sa.String(180)), field("request_key", sa.String(64)), stamp(),
               sa.UniqueConstraint("user_id", "request_key"))
timers = table("timer_sessions", key(), owner(), field("minutes", sa.Integer), stamp("started_at"),
               stamp("ends_at"), stamp("stopped_at", True))
devices = table("devices", key(), owner(), field("client_key", sa.String(160)), field("name", sa.String(100)),
                field("mode", sa.String(12)), field("battery", sa.Integer, nullable=True),
                stamp("last_connected_at", True), sa.UniqueConstraint("user_id", "client_key", "mode"))
device_logs = table("device_logs", key(), owner(), reference("device_id", "devices"),
                    field("action", sa.String(24)), field("detail", sa.String(250)), stamp())
events = table("events", key(), owner(), field("event_type", sa.String(48)),
               field("resource_id", sa.String(36)), stamp(), stamp("available_at"),
               field("status", sa.String(20)), field("retry_count", sa.Integer),
               field("idempotency_key", sa.String(96)), stamp("processed_at", True),
               field("error_message", sa.Text), field("payload", sa.JSON),
               sa.UniqueConstraint("user_id", "idempotency_key"))
notifications = table("notifications", key(), owner(), reference("event_id", "events"),
                      field("adapter", sa.String(24)), stamp(), sa.UniqueConstraint("event_id", "adapter"))
audit = table("audit_logs", key(), owner(), field("action", sa.String(40)),
              field("resource_id", sa.String(36)), stamp())


def now():
    return datetime.now(timezone.utc)


def utc(value):
    if value is None:
        return None
    return value.astimezone(timezone.utc) if value.tzinfo else value.replace(tzinfo=timezone.utc)


def uuid():
    return str(uuid4())


def database_url():
    address = os.getenv("LUNA_DATABASE_URL")
    if address:
        return address
    host = os.getenv("LUNA_DB_HOST")
    if host:
        return sa.URL.create("postgresql+psycopg", username="luna", password=os.environ["LUNA_DB_PASSWORD"],
                             host=host, database="luna")
    return f"sqlite:///{(DATA_DIR / 'luna.sqlite3').as_posix()}"


def make_engine():
    url = database_url()
    if sa.make_url(url).get_backend_name() == "sqlite":
        DATA_DIR.mkdir(parents=True, exist_ok=True)
    engine = sa.create_engine(url, pool_pre_ping=True)
    if sa.make_url(url).get_backend_name() == "sqlite":
        @sa.event.listens_for(engine, "connect")
        def sqlite_connection(connection, _):
            connection.execute("PRAGMA foreign_keys=ON")
            connection.execute("PRAGMA busy_timeout=5000")
    return engine


@contextmanager
def transaction(engine, *, write=False):
    with engine.connect() as conn:
        if write and conn.dialect.name == "sqlite":
            conn.exec_driver_sql("BEGIN IMMEDIATE")
        try:
            yield conn
        except BaseException:
            conn.rollback()
            raise
        else:
            conn.commit()


def insert(conn, relation, **values):
    row = {"id": uuid(), **values}
    conn.execute(relation.insert().values(**row))
    return row


def row_dict(record):
    return {key: utc(value) if isinstance(value, datetime) else value for key, value in record.items()}


def one(conn, statement):
    record = conn.execute(statement).mappings().first()
    return row_dict(record) if record else None


def many(conn, statement):
    return [row_dict(record) for record in conn.execute(statement).mappings()]


def owned(conn, relation, user_id, object_id):
    return one(conn, sa.select(relation).where(relation.c.user_id == user_id, relation.c.id == object_id))


def lock_account(conn, user_id):
    conn.execute(sa.select(users.c.id).where(users.c.id == user_id).with_for_update()).first()
