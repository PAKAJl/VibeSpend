#!/usr/bin/env python3
"""End-to-end tests for the VibeSpend sync server (stdlib unittest only).

Starts a real server subprocess on a random localhost port and talks to it
over HTTP, exactly like the Mac app and the iPhone PWA do.

Run: python3 server/test_server.py
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN = "test-token-0123456789abcdef"


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def entry(kind="expense", amount=45000, category_id=None, note="", date=1000.0,
          updated_at=None, deleted_at=None, entry_id=None):
    return {
        "id": entry_id or str(uuid.uuid4()),
        "kind": kind,
        "amountMinor": amount,
        "categoryID": category_id,
        "note": note,
        "date": date,
        "updatedAt": date if updated_at is None else updated_at,
        "deletedAt": deleted_at,
    }


def meta(updated_at=500.0, currency="₽", categories=None, income_categories=None):
    return {
        "currencySymbol": currency,
        "categories": categories if categories is not None else [
            {"id": str(uuid.uuid4()), "name": "Еда", "emoji": "🍽️"},
            {"id": str(uuid.uuid4()), "name": "Дом", "emoji": "🏠"},
        ],
        "incomeCategories": income_categories if income_categories is not None else [
            {"id": str(uuid.uuid4()), "name": "Зарплата", "emoji": "💼"},
        ],
        "updatedAt": updated_at,
    }


class ServerProcess:
    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="vibespend-test-")
        self.port = free_port()
        self.base = "http://127.0.0.1:%d" % self.port
        env = dict(os.environ, VIBESPEND_TOKEN=TOKEN, PYTHONDONTWRITEBYTECODE="1")
        self.proc = subprocess.Popen(
            [
                sys.executable, os.path.join(HERE, "server.py"),
                "--host", "127.0.0.1", "--port", str(self.port),
                "--data-dir", os.path.join(self.tmp, "data"),
                "--static", os.path.join(HERE, "static"),
            ],
            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        deadline = time.time() + 10
        while time.time() < deadline:
            try:
                with urllib.request.urlopen(self.base + "/health", timeout=1) as response:
                    if response.status == 200:
                        return
            except Exception:
                time.sleep(0.05)
        raise RuntimeError("server did not start")

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        shutil.rmtree(self.tmp, ignore_errors=True)


class ApiTestCase(unittest.TestCase):
    def setUp(self):
        self.server = ServerProcess()

    def tearDown(self):
        self.server.stop()

    def request(self, method, path, body=None, token=TOKEN, raw_body=None, content_type="application/json"):
        url = self.server.base + path
        data = None
        if raw_body is not None:
            data = raw_body.encode("utf-8") if isinstance(raw_body, str) else raw_body
        elif body is not None:
            data = json.dumps(body).encode("utf-8")
        request = urllib.request.Request(url, data=data, method=method)
        if token is not None:
            request.add_header("Authorization", "Bearer " + token)
        if data is not None:
            request.add_header("Content-Type", content_type)
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                payload = response.read()
                return response.status, json.loads(payload.decode("utf-8")) if payload else None
        except urllib.error.HTTPError as error:
            payload = error.read()
            try:
                parsed = json.loads(payload.decode("utf-8"))
            except Exception:
                parsed = None
            return error.code, parsed

    def test_health_no_auth(self):
        status, payload = self.request("GET", "/health", token=None)
        self.assertEqual(status, 200)
        self.assertTrue(payload["ok"])

    def test_api_requires_token(self):
        status, _ = self.request("GET", "/api/state", token=None)
        self.assertEqual(status, 401)
        status, _ = self.request("GET", "/api/state", token="wrong-token-000000000")
        self.assertEqual(status, 401)
        status, _ = self.request("POST", "/api/sync", body={"since": 0}, token=None)
        self.assertEqual(status, 401)

    def test_static_pwa_served_without_auth(self):
        with urllib.request.urlopen(self.server.base + "/", timeout=5) as response:
            html = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
            self.assertIn("VibeSpend", html)
        request = urllib.request.Request(self.server.base + "/../server.py")
        try:
            urllib.request.urlopen(request, timeout=5)
            self.fail("path traversal must not be served")
        except urllib.error.HTTPError as error:
            self.assertEqual(error.code, 404)

    def test_empty_state(self):
        status, payload = self.request("GET", "/api/state?since=0")
        self.assertEqual(status, 200)
        self.assertEqual(payload["entries"], [])
        self.assertIsNone(payload["meta"])
        self.assertGreaterEqual(payload["rev"], 0)

    def test_sync_push_then_pull_from_second_device(self):
        first = entry(note="обед")
        cat = meta()
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [first], "meta": cat})
        self.assertEqual(status, 200)
        self.assertEqual(len(payload["entries"]), 1)
        self.assertEqual(payload["entries"][0]["id"], first["id"])
        self.assertEqual(payload["entries"][0]["note"], "обед")
        self.assertEqual(payload["meta"]["currencySymbol"], "₽")
        rev = payload["rev"]

        # Second device with since=0 gets the entry and meta.
        status, second = self.request("GET", "/api/state?since=0")
        self.assertEqual(status, 200)
        self.assertEqual([e["id"] for e in second["entries"]], [first["id"]])
        self.assertEqual(len(second["meta"]["categories"]), 2)

        # Nothing new after rev.
        status, delta = self.request("GET", "/api/state?since=%d" % rev)
        self.assertEqual(delta["entries"], [])
        self.assertEqual(delta["rev"], rev)

    def test_last_write_wins_for_entries(self):
        entry_id = str(uuid.uuid4())
        older = entry(entry_id=entry_id, amount=10000, updated_at=2000.0)
        newer = entry(entry_id=entry_id, amount=20000, updated_at=3000.0)
        status, first = self.request("POST", "/api/entries", body=newer)
        self.assertEqual(status, 200)
        self.assertTrue(first["accepted"])
        # Older update is ignored.
        status, result = self.request("POST", "/api/entries", body=older)
        self.assertEqual(status, 200)
        self.assertFalse(result["accepted"])
        status, state = self.request("GET", "/api/state?since=0")
        stored = [e for e in state["entries"] if e["id"] == entry_id]
        self.assertEqual(len(stored), 1)
        self.assertEqual(stored[0]["amountMinor"], 20000)
        # Same timestamp again is idempotent.
        status, result = self.request("POST", "/api/entries", body=newer)
        self.assertFalse(result["accepted"])

    def test_delete_creates_tombstone_visible_to_clients(self):
        created = entry(date=1000.0, updated_at=1000.0)
        status, pushed = self.request("POST", "/api/sync", body={"since": 0, "entries": [created], "meta": meta()})
        rev_before = pushed["rev"]
        status, deleted = self.request("DELETE", "/api/entries/" + created["id"])
        self.assertEqual(status, 200)
        tombstone = deleted["entries"][0]
        self.assertEqual(tombstone["id"], created["id"])
        self.assertIsNotNone(tombstone["deletedAt"])
        self.assertGreater(tombstone["updatedAt"], 1000.0)
        self.assertGreater(deleted["rev"], rev_before)

        # Unknown id -> 404, malformed id -> 400.
        status, _ = self.request("DELETE", "/api/entries/" + str(uuid.uuid4()))
        self.assertEqual(status, 404)
        status, _ = self.request("DELETE", "/api/entries/not-a-uuid")
        self.assertEqual(status, 400)

    def test_meta_last_write_wins(self):
        first = meta(updated_at=100.0, currency="₽")
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": first})
        self.assertEqual(payload["meta"]["currencySymbol"], "₽")

        older = meta(updated_at=50.0, currency="old")
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": older})
        self.assertEqual(payload["meta"]["currencySymbol"], "₽")

        newer = meta(updated_at=200.0, currency="$")
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": newer})
        self.assertEqual(payload["meta"]["currencySymbol"], "$")

    def test_validation_errors(self):
        bad_bodies = [
            {"since": -1, "entries": []},
            {"since": "zero", "entries": []},
            {"since": 0, "entries": "nope"},
            {"since": 0, "entries": [{"id": "nope"}]},
            {"since": 0, "entries": [dict(entry(), kind="transfer")]},
            {"since": 0, "entries": [dict(entry(), amountMinor=0)]},
            {"since": 0, "entries": [dict(entry(), amountMinor=12.5)]},
            {"since": 0, "entries": [dict(entry(), amountMinor=True)]},
            {"since": 0, "entries": [dict(entry(), updatedAt="now")]},
            {"since": 0, "entries": [dict(entry(), deletedAt="now")]},
            {"since": 0, "entries": [], "meta": {"currencySymbol": "", "categories": [], "incomeCategories": [], "updatedAt": 1}},
            {"since": 0, "entries": [], "meta": {"currencySymbol": "₽", "categories": "x", "incomeCategories": [], "updatedAt": 1}},
        ]
        for body in bad_bodies:
            status, payload = self.request("POST", "/api/sync", body=body)
            self.assertEqual(status, 400, body)
            self.assertIn("error", payload)

        status, _ = self.request("POST", "/api/sync", raw_body="{not json")
        self.assertEqual(status, 400)

    def test_meta_budgets_roundtrip_and_validation(self):
        category_id = str(uuid.uuid4())
        with_budgets = meta(updated_at=10.0)
        with_budgets["budgets"] = [
            {"categoryID": None, "limitMinor": 5_000_000},
            {"categoryID": category_id, "limitMinor": 1_500_000},
        ]
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": with_budgets})
        self.assertEqual(status, 200)
        stored = payload["meta"]["budgets"]
        self.assertEqual(len(stored), 2)
        self.assertIsNone(stored[0]["categoryID"])
        self.assertEqual(stored[0]["limitMinor"], 5_000_000)
        self.assertEqual(stored[1]["categoryID"], category_id)
        self.assertEqual(stored[1]["limitMinor"], 1_500_000)

        status, state = self.request("GET", "/api/state?since=0")
        self.assertEqual(len(state["meta"]["budgets"]), 2)

        # Meta without a "budgets" key is accepted and clears them (whole-blob meta).
        newer = meta(updated_at=20.0)
        status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": newer})
        self.assertEqual(status, 200)
        self.assertEqual(payload["meta"]["budgets"], [])

        bad_budget_lists = [
            "nope",
            [123],
            [{"categoryID": None, "limitMinor": 0}],
            [{"categoryID": None, "limitMinor": -100}],
            [{"categoryID": None, "limitMinor": 12.5}],
            [{"categoryID": None, "limitMinor": True}],
            [{"categoryID": None}],
            [{"limitMinor": 100, "categoryID": "not-a-uuid"}],
        ]
        for budgets in bad_budget_lists:
            bad_meta = meta(updated_at=30.0)
            bad_meta["budgets"] = budgets
            status, payload = self.request("POST", "/api/sync", body={"since": 0, "entries": [], "meta": bad_meta})
            self.assertEqual(status, 400, budgets)
            self.assertIn("error", payload)

    def test_state_persists_across_requests(self):
        saved = entry(note="persist", date=5000.0, updated_at=5000.0)
        status, _ = self.request("POST", "/api/sync", body={"since": 0, "entries": [saved], "meta": meta()})
        self.assertEqual(status, 200)
        status, state = self.request("GET", "/api/state?since=0")
        notes = [e["note"] for e in state["entries"]]
        self.assertIn("persist", notes)
        # The database file really exists on disk.
        self.assertTrue(os.path.isfile(os.path.join(self.server.tmp, "data", "vibespend.db")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
