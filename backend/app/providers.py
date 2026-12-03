from typing import Protocol


class AIProvider(Protocol):
    name: str

    def reply(self, message: str) -> str: ...


class MockProvider:
    name = "mock"

    def reply(self, message):
        if not message.strip():
            return "已收到图片或记录。正式审核可以在管理页处理。"
        excerpt = message.strip()[:60]
        return f"收到你的记录「{excerpt}」。可以在任务页继续补充进度。"
