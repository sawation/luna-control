from dataclasses import dataclass
from datetime import timedelta
import hashlib
import hmac
import os
import re
import secrets

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
import jwt
from pydantic import BaseModel, Field
import sqlalchemy as sa

from . import db

router = APIRouter(prefix="/auth", tags=["auth"])
bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Account:
    id: str
    session_id: str


def secret():
    value = os.environ.get("LUNA_JWT_SECRET", "")
    if len(value.encode()) < 32:
        raise RuntimeError("LUNA_JWT_SECRET must be at least 32 bytes")
    return value


def encode(claims, seconds):
    timestamp = db.now()
    return jwt.encode({**claims, "iss": "luna-control", "iat": timestamp,
                       "exp": timestamp + timedelta(seconds=seconds)}, secret(), algorithm="HS256")


def decode(token, expected_type):
    try:
        claims = jwt.decode(token, secret(), algorithms=["HS256"], issuer="luna-control",
                            options={"require": ["exp", "iat", "sub"]})
        if claims.get("typ") != expected_type:
            raise ValueError("Unexpected token type")
        return claims
    except (jwt.InvalidTokenError, ValueError):
        raise HTTPException(401, "会话已失效，请重新登录") from None


def resolve(engine, token):
    claims = decode(token, "access")
    with db.transaction(engine) as conn:
        session = db.owned(conn, db.sessions, claims["sub"], claims.get("sid"))
    if not session or db.utc(session["expires_at"]) <= db.now():
        raise HTTPException(401, "会话已失效，请重新登录")
    return Account(claims["sub"], session["id"])


def account(request: Request, credentials: HTTPAuthorizationCredentials | None = Depends(bearer)):
    if credentials is None:
        raise HTTPException(401, "请先登录")
    return resolve(request.app.state.engine, credentials.credentials)


def password_hash(password, salt=None):
    salt = salt or secrets.token_hex(16)
    hashed = hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=2**15, r=8, p=1,
                            maxmem=64 * 1024 * 1024)
    return f"{salt}:{hashed.hex()}"


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def issue(conn, user_id, session_id=None):
    refresh = secrets.token_urlsafe(48)
    values = {"refresh_hash": digest(refresh), "expires_at": db.now() + timedelta(days=30)}
    if session_id:
        conn.execute(db.sessions.update().where(db.sessions.c.id == session_id).values(**values))
    else:
        session_id = db.insert(conn, db.sessions, user_id=user_id, **values)["id"]
    return {
        "access_token": encode({"sub": user_id, "sid": session_id, "typ": "access"}, 15 * 60),
        "refresh_token": f"{session_id}.{refresh}",
        "expires_in": 15 * 60,
        "user_id": user_id,
    }


class Credentials(BaseModel):
    email: str = Field(max_length=254)
    password: str = Field(min_length=10, max_length=128)


class Refresh(BaseModel):
    refresh_token: str = Field(max_length=160)


@router.post("/register", status_code=201)
def register(body: Credentials, request: Request):
    email = body.email.strip().lower()
    if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
        raise HTTPException(422, "请输入有效邮箱")
    try:
        with db.transaction(request.app.state.engine, write=True) as conn:
            user = db.insert(conn, db.users, email=email, password_hash=password_hash(body.password),
                             created_at=db.now())
            uid = user["id"]
            db.insert(conn, db.settings, user_id=uid, data={})
            db.insert(conn, db.personas, user_id=uid, data={"name": "Luna", "description": ""})
            db.insert(conn, db.conversations, user_id=uid, created_at=db.now())
            return issue(conn, uid)
    except sa.exc.IntegrityError:
        raise HTTPException(409, "此邮箱已注册") from None


@router.post("/login")
def login(body: Credentials, request: Request):
    with db.transaction(request.app.state.engine, write=True) as conn:
        user = db.one(conn, sa.select(db.users).where(db.users.c.email == body.email.strip().lower()))
        expected = user["password_hash"] if user else "00" * 16 + ":" + "00" * 64
        computed = password_hash(body.password, expected.split(":")[0])
        if not hmac.compare_digest(expected, computed) or not user:
            raise HTTPException(401, "邮箱或密码不正确")
        return issue(conn, user["id"])


@router.post("/refresh")
def refresh(body: Refresh, request: Request):
    session_id, _, token = body.refresh_token.partition(".")
    with db.transaction(request.app.state.engine, write=True) as conn:
        session = db.one(conn, sa.select(db.sessions).where(db.sessions.c.id == session_id).with_for_update())
        if (not session or db.utc(session["expires_at"]) <= db.now()
                or not hmac.compare_digest(session["refresh_hash"], digest(token))):
            raise HTTPException(401, "会话已失效，请重新登录")
        return issue(conn, session["user_id"], session_id)


@router.post("/logout", status_code=204)
def logout(request: Request, auth: Account = Depends(account)):
    with db.transaction(request.app.state.engine, write=True) as conn:
        conn.execute(db.sessions.delete().where(db.sessions.c.id == auth.session_id))
