import json

import pymysql
import pytest
from fastapi.testclient import TestClient

import main


class FakeCursor:
    def __init__(self, rows=None):
        self.rows = rows or []
        self.executed = []
        self.lastrowid = 42

    def execute(self, sql, params=None):
        self.executed.append((sql, params))

    def fetchall(self):
        return self.rows

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class FakeConn:
    def __init__(self, rows=None, fail=False):
        self.fail = fail
        self.cur = FakeCursor(rows)

    def ping(self):
        if self.fail:
            raise pymysql.OperationalError("down")

    def cursor(self):
        return self.cur

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class FakeCache:
    def __init__(self):
        self.store = {}

    def ping(self):
        return True

    def get(self, key):
        return self.store.get(key)

    def set(self, key, value, ex=None):
        self.store[key] = value

    def delete(self, key):
        self.store.pop(key, None)


@pytest.fixture
def cache(monkeypatch):
    fake = FakeCache()
    monkeypatch.setattr(main, "get_cache", lambda: fake)
    return fake


@pytest.fixture
def client():
    return TestClient(main.app)


def test_healthz_does_not_touch_backends(client, monkeypatch):
    monkeypatch.setattr(main, "get_writer", lambda: pytest.fail("no db in liveness"))
    assert client.get("/healthz").json() == {"status": "ok"}


def test_readyz_ok(client, cache, monkeypatch):
    monkeypatch.setattr(main, "get_writer", lambda: FakeConn())
    monkeypatch.setattr(main, "get_reader", lambda: FakeConn())
    r = client.get("/readyz")
    assert r.status_code == 200
    assert r.json()["ready"] is True


def test_readyz_fails_when_replica_down(client, cache, monkeypatch):
    monkeypatch.setattr(main, "get_writer", lambda: FakeConn())
    monkeypatch.setattr(main, "get_reader", lambda: FakeConn(fail=True))
    r = client.get("/readyz")
    assert r.status_code == 503
    assert r.json()["checks"]["mysql_reader"].startswith("error")


def test_notes_read_from_replica_then_cache(client, cache, monkeypatch):
    rows = [{"id": 1, "text": "hello", "created_at": "2026-12-10 10:00:00"}]
    monkeypatch.setattr(main, "get_reader", lambda: FakeConn(rows))
    first = client.get("/notes").json()
    assert first["source"] == "replica"
    assert first["notes"][0]["text"] == "hello"
    second = client.get("/notes").json()
    assert second["source"] == "cache"


def test_create_note_writes_to_primary_and_invalidates_cache(
    client, cache, monkeypatch
):
    writer = FakeConn()
    monkeypatch.setattr(main, "get_writer", lambda: writer)
    cache.store[main.CACHE_KEY] = json.dumps([])
    r = client.post("/notes", json={"text": "deploy is a non-event"})
    assert r.status_code == 201
    assert any("INSERT INTO notes" in sql for sql, _ in writer.cur.executed)
    assert main.CACHE_KEY not in cache.store


def test_create_note_returns_503_when_db_down(client, cache, monkeypatch):
    def boom():
        raise pymysql.OperationalError("down")

    monkeypatch.setattr(main, "get_writer", boom)
    assert client.post("/notes", json={"text": "x"}).status_code == 503


def test_metrics_exposed_with_route_labels(client):
    client.get("/healthz")
    body = client.get("/metrics").text
    assert 'route="/healthz"' in body
