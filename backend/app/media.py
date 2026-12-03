from io import BytesIO
import os

from fastapi import APIRouter, Depends, HTTPException, Request, UploadFile
from fastapi.responses import Response
from PIL import Image, ImageOps, UnidentifiedImageError
import sqlalchemy as sa

from . import db
from .security import Account, account, decode, encode

router = APIRouter(tags=["media"])
MAX_BYTES = 8 * 1024 * 1024
Image.MAX_IMAGE_PIXELS = 20_000_000
TYPES = {"image/jpeg", "image/png", "image/webp"}


class PrivateStorage:
    def __init__(self):
        self.root = db.DATA_DIR / "images"
        self.bucket = os.getenv("LUNA_S3_BUCKET")
        self._client = None

    @property
    def client(self):
        if self._client is None:
            import boto3
            self._client = boto3.client("s3", endpoint_url=os.getenv("LUNA_S3_ENDPOINT") or None)
        return self._client

    def put(self, key, content):
        if self.bucket:
            self.client.put_object(Bucket=self.bucket, Key=key, Body=content, ContentType="image/jpeg")
        else:
            self.root.mkdir(parents=True, exist_ok=True)
            (self.root / key).write_bytes(content)

    def read(self, key):
        if self.bucket:
            with self.client.get_object(Bucket=self.bucket, Key=key)["Body"] as body:
                return body.read()
        return (self.root / key).read_bytes()

    def delete(self, key):
        if self.bucket:
            self.client.delete_object(Bucket=self.bucket, Key=key)
        else:
            (self.root / key).unlink(missing_ok=True)


def clean_image(upload):
    if upload.content_type not in TYPES:
        raise HTTPException(415, "支持 JPEG、PNG 或 WebP 图片")
    data = upload.file.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise HTTPException(413, "图片不得超过 8 MB")
    try:
        with Image.open(BytesIO(data), formats=["PNG", "JPEG", "WEBP"]) as image:
            if image.width * image.height > Image.MAX_IMAGE_PIXELS:
                raise HTTPException(413, "图片不得超过 2000 万像素")
            image = ImageOps.exif_transpose(image).convert("RGB")
            image.thumbnail((2560, 2560))
            result = BytesIO()
            image.save(result, format="JPEG", quality=88)
            return result.getvalue()
    except (Image.DecompressionBombError, UnidentifiedImageError, OSError, ValueError):
        raise HTTPException(422, "无法读取此图片") from None


def image_link(attachment_id):
    signed = encode({"sub": attachment_id, "typ": "image"}, 300)
    return f"/api/media/{attachment_id}?signature={signed}"


def attachable(conn, user_id, attachment_id):
    image = db.owned(conn, db.attachments, user_id, attachment_id)
    if not image or image["message_id"]:
        raise HTTPException(404, "图片不存在或已用于消息")
    return image


@router.post("/attachments", status_code=201)
def upload(request: Request, file: UploadFile, auth: Account = Depends(account)):
    data = clean_image(file)
    storage = request.app.state.storage
    key = f"{db.uuid()}.jpg"
    storage.put(key, data)
    try:
        with db.transaction(request.app.state.engine, write=True) as conn:
            row = db.insert(conn, db.attachments, user_id=auth.id, message_id=None,
                            object_key=key, created_at=db.now())
    except Exception:
        storage.delete(key)
        raise
    return {"id": row["id"], "url": image_link(row["id"])}


@router.get("/media/{attachment_id}", include_in_schema=False)
def view(attachment_id: str, signature: str, request: Request):
    if decode(signature, "image")["sub"] != attachment_id:
        raise HTTPException(404, "图片不存在")
    with db.transaction(request.app.state.engine) as conn:
        image = db.one(conn, sa.select(db.attachments).where(db.attachments.c.id == attachment_id))
        if not image:
            raise HTTPException(404, "图片不存在")
        if image["message_id"]:
            message = db.owned(conn, db.messages, image["user_id"], image["message_id"])
            if not message or message["retracted"]:
                raise HTTPException(404, "图片不存在")
    return Response(request.app.state.storage.read(image["object_key"]), media_type="image/jpeg",
                    headers={"Cache-Control": "private, no-store", "Referrer-Policy": "no-referrer"})


@router.delete("/attachments/{attachment_id}", status_code=204)
def delete(attachment_id: str, request: Request, auth: Account = Depends(account)):
    with db.transaction(request.app.state.engine, write=True) as conn:
        db.lock_account(conn, auth.id)
        image = db.owned(conn, db.attachments, auth.id, attachment_id)
        if not image:
            raise HTTPException(404, "图片不存在")
        conn.execute(db.submissions.update().where(
            db.submissions.c.attachment_id == attachment_id).values(attachment_id=None))
        persona = db.one(conn, sa.select(db.personas).where(db.personas.c.user_id == auth.id))
        profile = dict(persona["data"])
        changed = False
        for field in ("avatar_id", "background_id"):
            if profile.get(field) == attachment_id:
                profile[field] = None
                changed = True
        if changed:
            conn.execute(db.personas.update().where(db.personas.c.id == persona["id"]).values(data=profile))
        conn.execute(db.attachments.delete().where(db.attachments.c.id == attachment_id))
    request.app.state.storage.delete(image["object_key"])
