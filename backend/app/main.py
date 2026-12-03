import asyncio
from contextlib import asynccontextmanager, suppress
import logging
import os
from pathlib import Path

from fastapi import FastAPI, HTTPException, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import api, db, media, profile, security
from .events import EventDispatcher

logger = logging.getLogger("luna.events")


class Hub:
    def __init__(self):
        self.loop = asyncio.get_running_loop()
        self.listeners = {}

    def signal(self, user_id):
        self.loop.call_soon_threadsafe(self._signal, user_id)

    def _signal(self, user_id):
        for signal in self.listeners.get(user_id, ()):
            signal.set()

    def listen(self, user_id):
        signal = asyncio.Event()
        self.listeners.setdefault(user_id, set()).add(signal)
        return signal

    def discard(self, user_id, signal):
        listeners = self.listeners[user_id]
        listeners.remove(signal)
        if not listeners:
            self.listeners.pop(user_id)


async def dispatch(app):
    worker = EventDispatcher(app.state.engine)
    elapsed = 60
    while True:
        try:
            if elapsed >= 30:
                await asyncio.to_thread(worker.queue_overdue)
                elapsed = 0
            for _ in range(25):
                uid = await asyncio.to_thread(worker.next_event)
                if uid is None:
                    break
                app.state.hub.signal(uid)
        except Exception:
            logger.exception("Event processing failed")
        await asyncio.sleep(1)
        elapsed += 1


def create_app(*, run_dispatcher=True):
    @asynccontextmanager
    async def lifespan(app):
        security.secret()
        app.state.engine = db.make_engine()
        app.state.hub = Hub()
        app.state.storage = media.PrivateStorage()
        task = asyncio.create_task(dispatch(app)) if run_dispatcher else None
        try:
            yield
        finally:
            if task:
                task.cancel()
                with suppress(asyncio.CancelledError):
                    await task
            app.state.engine.dispose()

    app = FastAPI(title="Luna Control API", lifespan=lifespan)
    origins = os.getenv("LUNA_WEB_ORIGINS", "http://localhost:7357,http://127.0.0.1:7357").split(",")
    origins = [origin.strip().rstrip("/") for origin in origins if origin.strip()]
    app.add_middleware(CORSMiddleware, allow_origins=origins, allow_methods=["*"], allow_headers=["*"])
    for router in (security.router, api.router, profile.router, media.router):
        app.include_router(router, prefix="/api")

    @app.get("/health")
    def health():
        return {"status": "ok"}

    @app.websocket("/api/live")
    async def live(websocket: WebSocket):
        origin = websocket.headers.get("origin")
        allowed = {f"http://{websocket.url.netloc}", f"https://{websocket.url.netloc}", *origins}
        if origin and origin not in allowed:
            await websocket.close(code=1008)
            return
        await websocket.accept()
        signal = None
        receiver = None
        change = None
        try:
            hello = await asyncio.wait_for(websocket.receive_json(), timeout=5)
            token = hello["access_token"]
            if not isinstance(token, str) or len(token) > 4096:
                raise ValueError("Invalid access token")
            auth = await asyncio.to_thread(security.resolve, app.state.engine, token)
            signal = app.state.hub.listen(auth.id)
            await websocket.send_json({"type": "ready"})
            receiver = asyncio.create_task(websocket.receive())
            while True:
                change = asyncio.create_task(signal.wait())
                done, _ = await asyncio.wait({receiver, change}, timeout=25, return_when=asyncio.FIRST_COMPLETED)
                if receiver in done:
                    if receiver.result()["type"] == "websocket.disconnect":
                        break
                    receiver = asyncio.create_task(websocket.receive())
                if change in done or not done:
                    await asyncio.to_thread(security.resolve, app.state.engine, token)
                    signal.clear()
                    await websocket.send_json({"type": "changed" if change in done else "heartbeat"})
                else:
                    change.cancel()
                if not change.done():
                    change.cancel()
        except (KeyError, TypeError, ValueError, HTTPException, asyncio.TimeoutError):
            await websocket.close(code=4401)
        except WebSocketDisconnect:
            pass
        finally:
            for pending in (receiver, change):
                if pending and not pending.done():
                    pending.cancel()
            if signal:
                app.state.hub.discard(auth.id, signal)

    admin_dir = db.ROOT / "apps" / "admin-web"
    app.mount("/admin", StaticFiles(directory=admin_dir, html=True), name="admin")
    client_dir = Path(os.getenv("LUNA_CLIENT_BUILD", db.ROOT / "apps" / "client" / "build" / "web"))
    if (client_dir / "index.html").is_file():
        app.mount("/app", StaticFiles(directory=client_dir, html=True), name="client")

    @app.get("/", include_in_schema=False)
    def home():
        return RedirectResponse("/app/" if (client_dir / "index.html").is_file() else "/admin/")

    return app


app = create_app()
