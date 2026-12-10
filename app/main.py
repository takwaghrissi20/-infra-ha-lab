"""Small notes API used to exercise the platform.

Writes go to the MySQL primary, reads go to the replica and are cached in
Redis. It exposes liveness/readiness probes and Prometheus metrics, which is
what the platform around it (Kubernetes, Helm, Prometheus) relies on.
"""

import json
import os
import time

import pymysql
import redis
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from pydantic import BaseModel, Field

DB_USER = os.getenv("DB_USER", "app")
DB_PASSWORD = os.getenv("DB_PASSWORD", "")
DB_NAME = os.getenv("DB_NAME", "app")
DB_WRITER_HOST = os.getenv("DB_WRITER_HOST", "mysql-writer")
DB_READER_HOST = os.getenv("DB_READER_HOST", "mysql-reader")
REDIS_URL = os.getenv("REDIS_URL", "redis://redis:6379/0")
CACHE_KEY = "notes:latest"
CACHE_TTL_SECONDS = int(os.getenv("CACHE_TTL_SECONDS", "10"))

REQUESTS = Counter(
    "http_requests_total", "HTTP requests handled", ["method", "route", "status"]
)
LATENCY = Histogram(
    "http_request_duration_seconds", "HTTP request latency", ["method", "route"]
)

app = FastAPI(title="hybrid-infra-lab API")


def connect(host: str):
    return pymysql.connect(
        host=host,
        user=DB_USER,
        password=DB_PASSWORD,
        database=DB_NAME,
        connect_timeout=2,
        autocommit=True,
        cursorclass=pymysql.cursors.DictCursor,
    )


def get_writer():
    return connect(DB_WRITER_HOST)


def get_reader():
    return connect(DB_READER_HOST)


_cache = None


def get_cache():
    global _cache
    if _cache is None:
        _cache = redis.Redis.from_url(REDIS_URL, socket_timeout=1)
    return _cache


SCHEMA = """
CREATE TABLE IF NOT EXISTS notes (
  id INT AUTO_INCREMENT PRIMARY KEY,
  text VARCHAR(500) NOT NULL,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
)
"""


class NoteIn(BaseModel):
    text: str = Field(min_length=1, max_length=500)


@app.middleware("http")
async def metrics_middleware(request: Request, call_next):
    start = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        # Use the route template (/notes) rather than the raw path to keep
        # label cardinality bounded.
        route = request.scope.get("route")
        label = route.path if route is not None else "unmatched"
        LATENCY.labels(request.method, label).observe(time.perf_counter() - start)
        REQUESTS.labels(request.method, label, str(status)).inc()


@app.get("/healthz")
def healthz():
    """Liveness: the process is up. Never depends on backends."""
    return {"status": "ok"}


@app.get("/readyz")
def readyz(response: Response):
    """Readiness: only receive traffic when MySQL and Redis are reachable."""
    checks = {}
    for name, probe in (
        ("mysql_writer", lambda: get_writer().ping()),
        ("mysql_reader", lambda: get_reader().ping()),
        ("redis", lambda: get_cache().ping()),
    ):
        try:
            probe()
            checks[name] = "ok"
        except Exception as exc:  # noqa: BLE001 - report any backend failure
            checks[name] = f"error: {exc.__class__.__name__}"
    ready = all(v == "ok" for v in checks.values())
    response.status_code = 200 if ready else 503
    return {"ready": ready, "checks": checks}


@app.get("/notes")
def list_notes():
    cache = get_cache()
    try:
        cached = cache.get(CACHE_KEY)
    except redis.RedisError:
        cached = None
    if cached:
        return {"source": "cache", "notes": json.loads(cached)}

    try:
        with get_reader() as conn, conn.cursor() as cur:
            cur.execute(
                "SELECT id, text, created_at FROM notes ORDER BY id DESC LIMIT 20"
            )
            rows = cur.fetchall()
    except pymysql.MySQLError as exc:
        raise HTTPException(status_code=503, detail="database unavailable") from exc

    notes = [{**r, "created_at": str(r["created_at"])} for r in rows]
    try:
        cache.set(CACHE_KEY, json.dumps(notes), ex=CACHE_TTL_SECONDS)
    except redis.RedisError:
        pass
    return {"source": "replica", "notes": notes}


@app.post("/notes", status_code=201)
def create_note(note: NoteIn):
    try:
        with get_writer() as conn, conn.cursor() as cur:
            cur.execute(SCHEMA)
            cur.execute("INSERT INTO notes (text) VALUES (%s)", (note.text,))
            note_id = cur.lastrowid
    except pymysql.MySQLError as exc:
        raise HTTPException(status_code=503, detail="database unavailable") from exc
    try:
        get_cache().delete(CACHE_KEY)
    except redis.RedisError:
        pass
    return {"id": note_id, "text": note.text}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
