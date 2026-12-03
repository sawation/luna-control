from datetime import datetime
from typing import Literal

from pydantic import BaseModel, Field


class MessageInput(BaseModel):
    body: str = Field(default="", max_length=8000)
    attachment_id: str | None = None
    request_key: str = Field(min_length=8, max_length=64)


class TaskInput(BaseModel):
    title: str = Field(min_length=1, max_length=180)
    description: str = Field(default="", max_length=4000)
    criteria: str = Field(default="", max_length=2000)
    category: str = Field(default="自定义任务", max_length=40)
    difficulty: Literal["easy", "normal", "hard"] = "normal"
    points: int = Field(default=10, ge=0, le=1000)
    deadline: datetime | None = None


class TaskStatus(BaseModel):
    status: Literal["pending", "paused", "cancelled"]


class ProofInput(BaseModel):
    body: str = Field(default="", max_length=4000)
    attachment_id: str | None = None


class ReviewInput(BaseModel):
    approved: bool
    note: str = Field(default="", max_length=2000)


class PointsInput(BaseModel):
    delta: int = Field(ge=-1000, le=1000)
    reason: str = Field(min_length=1, max_length=180)
    request_key: str = Field(min_length=8, max_length=64)


class TimerInput(BaseModel):
    minutes: int = Field(ge=1, le=720)


class PersonaInput(BaseModel):
    name: str = Field(min_length=1, max_length=60)
    description: str = Field(default="", max_length=4000)
    avatar_id: str | None = None
    background_id: str | None = None
    prompt: str = Field(default="", max_length=8000)
    voice: str = Field(default="", max_length=100)
    tone: str = Field(default="", max_length=400)
    review_standard: str = Field(default="", max_length=2000)
    memory: str = Field(default="", max_length=8000)
    strictness: int = Field(default=50, ge=0, le=100)
    gentleness: int = Field(default=50, ge=0, le=100)
    initiative: int = Field(default=50, ge=0, le=100)


class SettingsInput(BaseModel):
    events_paused: bool = False
    daily_event_limit: int = Field(default=100, ge=1, le=1000)
    merge_seconds: int = Field(default=5, ge=0, le=60)
    mock_enabled: bool = True
    notifications_enabled: bool = True
    display_name: str = Field(default="Luna Control", min_length=1, max_length=60)
    theme: Literal["dark", "dim"] = "dark"


class DeviceInput(BaseModel):
    client_key: str = Field(min_length=1, max_length=160)
    name: str = Field(min_length=1, max_length=100)
    mode: Literal["ble", "simulated"]
    action: Literal["connected", "disconnected", "battery_read"]
    battery: int | None = Field(default=None, ge=0, le=100)


class EventRequest(BaseModel):
    event_type: Literal["daily_tasks.requested", "daily_summary.requested", "weekly_summary.requested"]
    request_key: str = Field(min_length=8, max_length=64)


class DeletionRequest(BaseModel):
    password: str = Field(min_length=10, max_length=128)
