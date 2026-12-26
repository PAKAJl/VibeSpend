#!/usr/bin/env python3
"""VibeSpend sync server.

Zero-dependency Python 3 (stdlib only): a small JSON API over SQLite plus
the static PWA that is opened on the iPhone through the VPN tunnel.

Run:
    VIBESPEND_TOKEN=... python3 server.py --host <vpn-bridge-ip> --port 8787 \
        --data-dir /var/lib/vibespend --static ./static

`--host` should be the host-side address of the VPN bridge (see README), so
the service is reachable from VPN clients and not from the public internet.
"""
from __future__ import annotations

import argparse
import hmac
import json
import os
import sqlite3
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

MAX_BODY_BYTES = 2 * 1024 * 1024
MAX_ENTRIES_PER_REQUEST = 50_000
MAX_NOTE_LENGTH = 1000
MAX_NAME_LENGTH = 100
MAX_CATEGORIES = 200

CONTENT_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".webmanifest": "application/manifest+json; charset=utf-8",
    ".png": "image/png",
    ".txt": "text/plain; charset=utf-8",
}


class ApiError(ValueError):
    """Client-visible 400 error."""


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------

def _number(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ApiError("%s must be a number" % name)
    value = float(value)
    if value != value or value in (float("inf"), float("-inf")):
        raise ApiError("%s must be a finite number" % name)
    return value


def _optional_number(value, name):
    if value is None:
        return None
    return _number(value, name)


def _uuid_string(value, name):
    if not isinstance(value, str):
        raise ApiError("%s must be a string" % name)
    try:
        uuid.UUID(value)
    except (ValueError, AttributeError, TypeError):
        raise ApiError("%s must be a UUID" % name)
    return value


def validate_entry(raw):
    if not isinstance(raw, dict):
        raise ApiError("entry must be an object")
    entry_id = _uuid_string(raw.get("id"), "id")
    kind = raw.get("kind")
    if kind not in ("expense", "income"):
        raise ApiError("kind must be 'expense' or 'income'")
    amount = raw.get("amountMinor")
    if isinstance(amount, bool) or not isinstance(amount, int) or amount <= 0:
        raise ApiError("amountMinor must be a positive integer")
    category_id = raw.get("categoryID")
    if category_id is not None:
        category_id = _uuid_string(category_id, "categoryID")
    note = raw.get("note")
    if note is None:
        note = ""
    if not isinstance(note, str) or len(note) > MAX_NOTE_LENGTH:
        raise ApiError("note must be a string up to %d characters" % MAX_NOTE_LENGTH)
    date = _number(raw.get("date"), "date")
    updated_at = _number(raw.get("updatedAt"), "updatedAt")
    deleted_at = _optional_number(raw.get("deletedAt"), "deletedAt")
    return {
        "id": entry_id,
        "kind": kind,
        "amountMinor": amount,
        "categoryID": category_id,
        "note": note,
        "date": date,
        "updatedAt": updated_at,
        "deletedAt": deleted_at,
    }


def validate_category(raw):
    if not isinstance(raw, dict):
        raise ApiError("category must be an object")
    category_id = _uuid_string(raw.get("id"), "category.id")
    name = raw.get("name")
    if not isinstance(name, str) or not name.strip() or len(name) > MAX_NAME_LENGTH:
        raise ApiError("category.name must be a non-empty string up to %d characters" % MAX_NAME_LENGTH)
    emoji = raw.get("emoji")
    if not isinstance(emoji, str) or len(emoji) > 16:
        raise ApiError("category.emoji must be a short string")
    return {"id": category_id, "name": name, "emoji": emoji}


def validate_category_list(raw, name):
    if not isinstance(raw, list) or len(raw) > MAX_CATEGORIES:
        raise ApiError("%s must be a list of up to %d categories" % (name, MAX_CATEGORIES))
    return [validate_category(item) for item in raw]


def validate_budget(raw):
    if not isinstance(raw, dict):
        raise ApiError("budget must be an object")
    category_id = raw.get("categoryID")
    if category_id is not None:
        category_id = _uuid_string(category_id, "budget.categoryID")
    limit = raw.get("limitMinor")
    if isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0:
        raise ApiError("budget.limitMinor must be a positive integer")
    return {"categoryID": category_id, "limitMinor": limit}


def validate_meta(raw):
    if not isinstance(raw, dict):
        raise ApiError("meta must be an object")
    symbol = raw.get("currencySymbol")
    if not isinstance(symbol, str) or not symbol or len(symbol) > 8:
        raise ApiError("meta.currencySymbol must be a short non-empty string")
    raw_budgets = raw.get("budgets", [])
    if not isinstance(raw_budgets, list) or len(raw_budgets) > MAX_CATEGORIES:
        raise ApiError("meta.budgets must be a list of up to %d budgets" % MAX_CATEGORIES)
    return {
        "currencySymbol": symbol,
        "categories": validate_category_list(raw.get("categories"), "meta.categories"),
        "incomeCategories": validate_category_list(raw.get("incomeCategories"), "meta.incomeCategories"),
        "budgets": [validate_budget(item) for item in raw_budgets],
        "updatedAt": _number(raw.get("updatedAt"), "meta.updatedAt"),
    }


# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

class Store:
    """SQLite storage with a single monotonic `rev` counter.

    Every accepted write bumps `rev`; clients ask for everything with
    `rev > since`, which makes delta sync trivial and independent of
    device clocks (clocks are only used for last-write-wins ties).
    """

    def __init__(self, db_path):
        self.db_path = db_path
        self.lock = threading.Lock()
        directory = os.path.dirname(db_path)
        if directory:
            os.makedirs(directory, exist_ok=True)
        self._init_db()

    def _connect(self):
        conn = sqlite3.connect(self.db_path, timeout=10, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout = 10000")
        return conn

    def _init_db(self):
        conn = self._connect()
        try:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS entries (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    amount_minor INTEGER NOT NULL,
                    category_id TEXT,
                    note TEXT NOT NULL DEFAULT '',
                    date REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    deleted_at REAL,
                    rev INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_entries_rev ON entries(rev);
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at REAL NOT NULL,
                    rev INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS counters (
                    name TEXT PRIMARY KEY,
                    value INTEGER NOT NULL
                );
                INSERT OR IGNORE INTO counters(name, value) VALUES ('rev', 0);
                """
            )
        finally:
            conn.close()

    @staticmethod
    def _row_to_entry(row):
        return {
            "id": row["id"],
            "kind": row["kind"],
            "amountMinor": row["amount_minor"],
            "categoryID": row["category_id"],
            "note": row["note"],
            "date": row["date"],
            "updatedAt": row["updated_at"],
            "deletedAt": row["deleted_at"],
        }

    @staticmethod
    def _row_to_meta(row):
        if row is None:
            return None
        data = json.loads(row["value"])
        # Rows stored before budgets existed get an empty list.
        data.setdefault("budgets", [])
        data["updatedAt"] = row["updated_at"]
        return data

    @staticmethod
    def _next_rev(conn):
        conn.execute("UPDATE counters SET value = value + 1 WHERE name = 'rev'")
        return int(conn.execute("SELECT value FROM counters WHERE name = 'rev'").fetchone()[0])

    @staticmethod
    def _current_rev(conn):
        row = conn.execute("SELECT value FROM counters WHERE name = 'rev'").fetchone()
        return int(row[0]) if row is not None else 0

    def _apply_entry(self, conn, entry):
        existing = conn.execute(
            "SELECT updated_at FROM entries WHERE id = ?", (entry["id"],)
        ).fetchone()
        if existing is not None and entry["updatedAt"] <= existing["updated_at"]:
            return False
        rev = self._next_rev(conn)
        conn.execute(
            """
            INSERT INTO entries (id, kind, amount_minor, category_id, note, date, updated_at, deleted_at, rev)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                amount_minor = excluded.amount_minor,
                category_id = excluded.category_id,
                note = excluded.note,
                date = excluded.date,
                updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at,
                rev = excluded.rev
            """,
            (
                entry["id"],
                entry["kind"],
                entry["amountMinor"],
                entry["categoryID"],
                entry["note"],
                entry["date"],
                entry["updatedAt"],
                entry["deletedAt"],
                rev,
            ),
        )
        return True

    def _apply_meta(self, conn, meta):
        existing = conn.execute("SELECT updated_at FROM meta WHERE key = 'meta'").fetchone()
        if existing is not None and meta["updatedAt"] <= existing["updated_at"]:
            return False
        rev = self._next_rev(conn)
        value = json.dumps(
            {
                "currencySymbol": meta["currencySymbol"],
                "categories": meta["categories"],
                "incomeCategories": meta["incomeCategories"],
                "budgets": meta["budgets"],
            },
            ensure_ascii=False,
        )
        conn.execute(
            """
            INSERT INTO meta (key, value, updated_at, rev) VALUES ('meta', ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                value = excluded.value,
                updated_at = excluded.updated_at,
                rev = excluded.rev
            """,
            (value, meta["updatedAt"], rev),
        )
        return True

    def _state(self, conn, since):
        rows = conn.execute(
            "SELECT * FROM entries WHERE rev > ? ORDER BY rev ASC", (since,)
        ).fetchall()
        meta_row = conn.execute("SELECT * FROM meta WHERE key = 'meta'").fetchone()
        return {
            "rev": self._current_rev(conn),
            "entries": [self._row_to_entry(row) for row in rows],
            "meta": self._row_to_meta(meta_row),
        }

    def state(self, since):
        conn = self._connect()
        try:
            return self._state(conn, since)
        finally:
            conn.close()

    def sync(self, since, entries, meta):
        with self.lock:
            conn = self._connect()
            try:
                conn.execute("BEGIN IMMEDIATE")
                for entry in entries:
                    self._apply_entry(conn, entry)
                if meta is not None:
                    self._apply_meta(conn, meta)
                conn.execute("COMMIT")
            except Exception:
                conn.execute("ROLLBACK")
                raise
            try:
                return self._state(conn, since)
            finally:
                conn.close()

    def upsert_single(self, entry):
        with self.lock:
            conn = self._connect()
            try:
                conn.execute("BEGIN IMMEDIATE")
                accepted = self._apply_entry(conn, entry)
                rev = self._current_rev(conn)
                conn.execute("COMMIT")
            except Exception:
                conn.execute("ROLLBACK")
                raise
            finally:
                conn.close()
        return {"rev": rev, "accepted": accepted}

    def delete_entry(self, entry_id):
        with self.lock:
            conn = self._connect()
            try:
                conn.execute("BEGIN IMMEDIATE")
                row = conn.execute("SELECT * FROM entries WHERE id = ?", (entry_id,)).fetchone()
                if row is None:
                    conn.execute("ROLLBACK")
                    return None
                now = time.time()
                updated_at = max(now, float(row["updated_at"]) + 0.001)
                rev = self._next_rev(conn)
                conn.execute(
                    "UPDATE entries SET deleted_at = ?, updated_at = ?, rev = ? WHERE id = ?",
                    (now, updated_at, rev, entry_id),
                )
                result = self._state(conn, rev - 1)
                conn.execute("COMMIT")
                return result
            except Exception:
                conn.execute("ROLLBACK")
                raise
            finally:
                conn.close()


# ---------------------------------------------------------------------------
# HTTP
# ---------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    server_version = "VibeSpend/1.0"
    store = None  # type: Store
    token = ""
    static_dir = ""

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    # -- helpers ---------------------------------------------------------

    def _send_bytes(self, status, body, content_type, cache_control="no-store"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache_control)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        try:
            self.wfile.write(body)
        except BrokenPipeError:
            pass

    def _send_json(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self._send_bytes(status, body, "application/json; charset=utf-8")

    def _authorized(self):
        header = self.headers.get("Authorization", "")
        prefix = "Bearer "
        if not header.startswith(prefix):
            return False
        provided = header[len(prefix):].strip().encode("utf-8")
        expected = self.token.encode("utf-8")
        return hmac.compare_digest(provided, expected)

    def _read_json(self):
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            raise ApiError("invalid Content-Length")
        if length <= 0:
            raise ApiError("empty request body")
        if length > MAX_BODY_BYTES:
            raise ApiError("request body is too large")
        raw = self.rfile.read(length)
        try:
            return json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise ApiError("invalid JSON")

    # -- static PWA ------------------------------------------------------

    def _serve_static(self, path):
        name = path.lstrip("/") or "index.html"
        if "/" in name or "\\" in name or name.startswith(".") or ".." in name:
            return self._send_json(404, {"error": "not found"})
        full_path = os.path.join(self.static_dir, name)
        if not os.path.isfile(full_path):
            return self._send_json(404, {"error": "not found"})
        extension = os.path.splitext(name)[1].lower()
        content_type = CONTENT_TYPES.get(extension, "application/octet-stream")
        with open(full_path, "rb") as handle:
            body = handle.read()
        cache = "public, max-age=3600" if extension in (".png",) else "no-cache"
        return self._send_bytes(200, body, content_type, cache_control=cache)

    # -- routes ----------------------------------------------------------

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/health":
            return self._send_json(200, {"ok": True, "service": "vibespend"})
        if path.startswith("/api/"):
            if not self._authorized():
                return self._send_json(401, {"error": "unauthorized"})
            if path == "/api/state":
                query = parse_qs(parsed.query)
                try:
                    since = int(query.get("since", ["0"])[0])
                except ValueError:
                    return self._send_json(400, {"error": "since must be an integer"})
                if since < 0:
                    since = 0
                return self._send_json(200, self.store.state(since))
            return self._send_json(404, {"error": "not found"})
        return self._serve_static(path)

    def do_POST(self):
        path = urlparse(self.path).path
        if path not in ("/api/sync", "/api/entries"):
            return self._send_json(404, {"error": "not found"})
        if not self._authorized():
            return self._send_json(401, {"error": "unauthorized"})
        try:
            body = self._read_json()
            if path == "/api/sync":
                if not isinstance(body, dict):
                    raise ApiError("body must be an object")
                since = body.get("since", 0)
                if isinstance(since, bool) or not isinstance(since, int) or since < 0:
                    raise ApiError("since must be a non-negative integer")
                raw_entries = body.get("entries", [])
                if not isinstance(raw_entries, list) or len(raw_entries) > MAX_ENTRIES_PER_REQUEST:
                    raise ApiError("entries must be a list")
                entries = [validate_entry(item) for item in raw_entries]
                meta = validate_meta(body["meta"]) if body.get("meta") is not None else None
                return self._send_json(200, self.store.sync(since, entries, meta))
            entry = validate_entry(body)
            return self._send_json(200, self.store.upsert_single(entry))
        except ApiError as error:
            return self._send_json(400, {"error": str(error)})

    def do_DELETE(self):
        path = urlparse(self.path).path
        if not path.startswith("/api/entries/"):
            return self._send_json(404, {"error": "not found"})
        if not self._authorized():
            return self._send_json(401, {"error": "unauthorized"})
        entry_id = path[len("/api/entries/"):]
        try:
            uuid.UUID(entry_id)
        except (ValueError, AttributeError, TypeError):
            return self._send_json(400, {"error": "id must be a UUID"})
        result = self.store.delete_entry(entry_id)
        if result is None:
            return self._send_json(404, {"error": "not found"})
        return self._send_json(200, result)


def make_server(host, port, data_dir, static_dir, token):
    os.makedirs(data_dir, exist_ok=True)
    store = Store(os.path.join(data_dir, "vibespend.db"))
    handler = type(
        "VibeSpendHandler",
        (Handler,),
        {"store": store, "token": token, "static_dir": static_dir},
    )
    server = ThreadingHTTPServer((host, port), handler)
    server.daemon_threads = True
    return server


def main(argv=None):
    parser = argparse.ArgumentParser(description="VibeSpend sync server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--data-dir", default="./data")
    parser.add_argument("--static", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "static"))
    parser.add_argument("--token", default="")
    args = parser.parse_args(argv)

    token = (args.token or os.environ.get("VIBESPEND_TOKEN", "")).strip()
    if len(token) < 16:
        sys.exit("VIBESPEND_TOKEN is missing or shorter than 16 characters")
    if not os.path.isdir(args.static):
        sys.exit("static directory not found: %s" % args.static)

    server = make_server(args.host, args.port, args.data_dir, args.static, token)
    print("VibeSpend server listening on http://%s:%d" % (args.host, args.port), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
