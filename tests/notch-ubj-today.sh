#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/.." && pwd)"
helper="$repo_dir/bars/widgets/ruixen.notch/ubj-today.py"
panel="$repo_dir/bars/widgets/ruixen.notch/UbjTodayPanel.qml"
kanban="$repo_dir/bars/widgets/ruixen.notch/KanbanContent.qml"

pass=0
fail=0
check() {
  local label="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then
    printf '  PASS  %s\n' "$label"
    pass=$((pass + 1))
  else
    printf '  FAIL  %s (got %q, want %q)\n' "$label" "$got" "$want" >&2
    fail=$((fail + 1))
  fi
}

check "ubj-today.py exists and is executable" "$([[ -x "$helper" ]] && echo yes || echo no)" "yes"
check "UbjTodayPanel.qml gates Timer on active && visible" "$(grep -c 'running: root.active && root.visible' "$panel")" "1"
check "KanbanContent.qml wires UbjTodayPanel with active guard" "$(grep -c 'active: root.active && root.viewMode === "ubj"' "$kanban")" "1"

# req_0205550595cf button inventory: the panel's only control is the read-only
# Refresh, and its only process is the GET-only reader. Adding an operator
# action control must update this inventory AND gate it on `allowed_actions`.
check "UbjTodayPanel.qml has exactly one click target" "$(grep -c 'MouseArea {' "$panel")" "1"
check "UbjTodayPanel.qml's click target is read-only refresh" "$(grep -c 'onClicked: root.refresh()' "$panel")" "1"
check "UbjTodayPanel.qml launches exactly one process (the reader)" "$(grep -c 'Process {' "$panel")" "1"
check "UbjTodayPanel.qml has no direct control-plane dispatch" "$(grep -c -E 'XMLHttpRequest|curl|POST|/api/' "$panel" || true)" "0"
check "ubj-today.py issues exactly one kind of request" "$(grep -c 'method=' "$helper")" "1"
check "ubj-today.py request method is GET" "$(grep -c 'method="GET"' "$helper")" "1"

python3 - "$helper" <<'PY'
import http.server, json, os, socketserver, subprocess, sys, tempfile, threading, time

helper = sys.argv[1]
secret = "ubj-secret-test-key-999"
# When set, optional endpoints sleep past ubj-today.py's OPTIONAL_TIMEOUT (2s).
slow_optional = threading.Event()

# UBJ GET /api/operator/allowed-actions v1.0 (docs/ubj-observations/req-0205550595cf.md).
def actions_doc(halted=False, permit=True, **overrides):
    def act(aid, method, path, mutating, dry_run, permitted):
        return {"id": aid, "label": aid.replace("_", " "), "method": method, "path": path,
                "mutating": mutating, "dry_run": dry_run, "permitted": permitted,
                "reason": "" if permitted else "denied by UBJ"}
    gated = permit and not halted
    doc = {
        "schema_version": "1.0", "control_plane": "ubj", "generated_at": "2026-11-29T00:00:00Z",
        "halted": halted, "halt_reason": "AUTOMATION_HALT" if halted else "",
        "nightly_enabled": True, "paused": False, "current_night_id": "n1",
        "current_night_spent": 0, "budget_total": 2, "manual_run_requires_override": False,
        "actions": [
            act("office_refresh", "GET", "/api/office?days=7", False, False, True),
            act("sweep_parked_dry_run", "POST", "/api/autonomy/sweep-parked?dry_run=true", False, True, gated),
            act("sweep_parked", "POST", "/api/autonomy/sweep-parked", True, False, gated),
            act("autonomy_run_once", "POST", "/api/autonomy/run-once", True, False, False),
            act("autonomy_resume", "POST", "/api/autonomy/resume", True, False, False),
        ],
    }
    doc.update(overrides)
    return doc

actions_response = {"doc": actions_doc(), "status": 200}
requests_seen = []

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def _refuse_non_get(self):
        requests_seen.append((self.command, self.path))
        self.send_response(405)
        self.end_headers()
    do_POST = do_PUT = do_PATCH = do_DELETE = _refuse_non_get
    def do_GET(self):
        requests_seen.append((self.command, self.path))
        if self.headers.get("X-API-Key") != secret:
            self.send_response(401)
            self.end_headers()
            return
        if self.path.startswith("/api/office"):
            payload = {
                "totals": {"working": 2, "waiting_on_user": 1, "stalled": 0, "failing_checks": 1, "unpushed_projects": 1, "rooms": 2},
                "rooms": [
                    {"name": "UseBestJudgement", "waiting_on_user": 1, "check": "passing", "git": {"unpushed": 0}},
                    {"name": "ruixen-shell", "waiting_on_user": 0, "check": "failing", "git": {"unpushed": 2}},
                ],
                "archive": [],
            }
        elif slow_optional.is_set() and self.path.startswith(("/api/autonomy/priorities", "/api/backlog/board", "/api/operator/allowed-actions")):
            time.sleep(8)
            self.send_response(504)
            self.end_headers()
            return
        elif self.path == "/api/operator/allowed-actions":
            if actions_response["status"] != 200:
                self.send_response(actions_response["status"])
                self.end_headers()
                return
            payload = actions_response["doc"]
        elif self.path.startswith("/api/backlog/board"):
            payload = {
                "counts": {"ready": 3, "blocked": 1, "held": 2, "in_progress": 1, "done": 7},
                "columns": {
                    "ready": [{"title": "a", "flagged": True}, {"title": "b"}, {"title": "c", "flagged": False}],
                    "blocked": [{"title": "d", "flagged": True}],
                    "done": [{"title": "e"}],
                },
            }
        elif self.path.startswith("/api/autonomy/priorities"):
            payload = {
                "policy": {"compute_distribution_mode": "quota_weighted"},
                "supply": {
                    "admission": {"status": "disabled", "detail": "Nightly autonomy disabled"},
                    "budget": {"remaining": 1, "total": 2},
                    "agents": {"eligible": ["claude"], "headroom": {"claude": 97.0}},
                },
                "allocation": {
                    "allocated": [{"slot": 1, "wave": 1, "project_name": "UseBestJudgement", "assigned_agent": "claude", "title": "Fix quiescence"}],
                },
            }
        else:
            self.send_response(404)
            self.end_headers()
            return
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    def handle_error(self, request, client_address):
        pass  # slow handlers write to sockets the helper already abandoned

with Server(("127.0.0.1", 0), Handler) as srv:
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    with tempfile.TemporaryDirectory() as tmp:
        cfg_path = os.path.join(tmp, "config.json")
        with open(cfg_path, "w") as fh:
            json.dump({"api_port": port, "api_key": secret}, fh)
        env = {**os.environ, "UBJ_CONFIG_PATH": cfg_path}
        out = subprocess.check_output(["python3", helper], env=env, text=True)
        assert secret not in out, "API key leaked into stdout!"
        data = json.loads(out)
        assert data["online"] is True, data
        assert data["summary"]["waiting_on_user"] == 1
        assert len(data["attention"]) == 3
        assert data["compute"]["eligible_agents"] == ["claude (97%)"]
        assert data["compute"]["slots"][0]["agent"] == "claude"

        # Backlog board summary fields
        backlog = data["backlog"]
        for field, want in {"ready": 3, "blocked": 1, "held": 2, "done": 7, "flagged": 2}.items():
            assert backlog.get(field) == want, (field, backlog)

        # Slow optional endpoints are capped and degrade to empty sections
        slow_optional.set()
        t0 = time.monotonic()
        out_slow = subprocess.check_output(["python3", helper], env=env, text=True, timeout=10)
        elapsed = time.monotonic() - t0
        slow_optional.clear()
        dslow = json.loads(out_slow)
        assert dslow["online"] is True, dslow
        assert dslow["summary"]["waiting_on_user"] == 1
        assert dslow["compute"] == {} and dslow["backlog"] == {}, dslow
        assert dslow["allowed_actions"] == [] and dslow["actions_status"] == "unavailable", dslow
        # Two optional requests capped at 2s each (~4s); an uncapped/3s default would take >=6s.
        assert elapsed < 5.5, f"optional endpoints stalled helper for {elapsed:.1f}s"

        # --- req_0205550595cf: allowed_actions mirrors only what UBJ permits ---
        def run_actions(doc=None, status=200):
            actions_response["doc"], actions_response["status"] = doc, status
            d = json.loads(subprocess.check_output(["python3", helper], env=env, text=True, timeout=10))
            assert d["online"] is True, d
            assert d["summary"]["waiting_on_user"] == 1, d  # denial never degrades the read-only panel
            return d, [a["id"] for a in d["allowed_actions"]]

        # Permitted: exactly UBJ's permitted:true set, with UBJ's own method/path.
        ids = [a["id"] for a in data["allowed_actions"]]
        assert ids == ["office_refresh", "sweep_parked_dry_run", "sweep_parked"], data
        assert data["actions_status"] == "ok" and data["actions_halted"] is False, data
        by_id = {a["id"]: a for a in data["allowed_actions"]}
        assert by_id["sweep_parked_dry_run"] == {
            "id": "sweep_parked_dry_run", "label": "sweep parked dry run", "method": "POST",
            "path": "/api/autonomy/sweep-parked?dry_run=true", "mutating": False, "dry_run": True,
        }, by_id
        assert "permitted" not in by_id["office_refresh"] and "reason" not in by_id["office_refresh"]

        # Denied: UBJ says permitted:false -> not offered.
        d, ids = run_actions(actions_doc(permit=False))
        assert ids == ["office_refresh"] and d["actions_status"] == "ok", d

        # Halted (UBJ's own fail-closed response): no mutating or dry-run action offered.
        d, ids = run_actions(actions_doc(halted=True))
        assert ids == ["office_refresh"] and d["actions_halted"] is True, d

        # Halted but inconsistent (still marks mutating actions permitted): still not offered.
        bad = actions_doc(halted=True)
        for a in bad["actions"]:
            a["permitted"] = True
        d, ids = run_actions(bad)
        assert ids == ["office_refresh"] and d["actions_halted"] is True, d

        # Truthy-but-not-true permitted values are denied; malformed actions are dropped.
        odd = actions_doc()
        odd["actions"][1]["permitted"] = "true"
        odd["actions"][2]["permitted"] = 1
        odd["actions"] += [
            {"id": "evil_host", "label": "x", "method": "POST", "path": "http://example.invalid/api/x", "mutating": True, "dry_run": False, "permitted": True},
            {"id": "evil_netloc", "label": "x", "method": "POST", "path": "/api//example.invalid/x", "mutating": True, "dry_run": False, "permitted": True},
            {"id": "bad_method", "label": "x", "method": "DELETE", "path": "/api/x", "mutating": True, "dry_run": False, "permitted": True},
            {"id": "no_flags", "label": "x", "method": "POST", "path": "/api/x", "permitted": True},
            {"id": "office_refresh", "label": "dup", "method": "POST", "path": "/api/dup", "mutating": True, "dry_run": False, "permitted": True},
            "not-an-object",
        ]
        d, ids = run_actions(odd)
        assert ids == ["office_refresh"], d
        assert d["allowed_actions"][0]["method"] == "GET", d

        # Unrecognized schema/control plane, missing halt flag, malformed body, unavailable endpoint: all denied.
        for doc, status, want in [
            (actions_doc(schema_version="2.0"), 200, "unsupported_schema"),
            (actions_doc(schema_version=1.0), 200, "unsupported_schema"),
            ({k: v for k, v in actions_doc().items() if k != "schema_version"}, 200, "unsupported_schema"),
            (actions_doc(control_plane="axiom"), 200, "unsupported_control_plane"),
            ({k: v for k, v in actions_doc().items() if k != "halted"}, 200, "malformed"),
            (actions_doc(halted="false"), 200, "malformed"),
            (actions_doc(actions={"office_refresh": True}), 200, "malformed"),
            ([actions_doc()], 200, "unsupported_schema"),
            (None, 404, "unavailable"),
            (None, 500, "unavailable"),
            (None, 403, "unavailable"),
        ]:
            d, ids = run_actions(doc, status)
            assert ids == [] and d["actions_status"] == want and d["actions_halted"] is None, (want, d)
        actions_response["doc"], actions_response["status"] = actions_doc(), 200

        # The helper reads the permission document and never dispatches: GET only, ever.
        assert ("GET", "/api/operator/allowed-actions") in requests_seen, requests_seen
        assert {m for m, _ in requests_seen} == {"GET"}, requests_seen
        assert not any("sweep-parked" in p or "run-once" in p or "resume" in p for _, p in requests_seen), requests_seen

        # Bad key returns offline cleanly without leaking secret
        with open(cfg_path, "w") as fh:
            json.dump({"api_port": port, "api_key": "wrong-key"}, fh)
        out_401 = subprocess.check_output(["python3", helper], env=env, text=True)
        d401 = json.loads(out_401)
        assert d401["online"] is False
        assert "401" in d401["error"]
        assert d401["allowed_actions"] == [] and d401["actions_status"] == "offline", d401
        assert {m for m, _ in requests_seen} == {"GET"}, requests_seen
    srv.shutdown()

# Offline port degrades cleanly
env_off = {**os.environ, "UBJ_CONFIG_PATH": "/nonexistent/ubj/config.json", "UBJ_API_PORT": "1"}
out_off = subprocess.check_output(["python3", helper], env=env_off, text=True)
doff = json.loads(out_off)
assert doff["online"] is False
assert "offline" in doff["error"].lower()
assert doff["allowed_actions"] == [] and doff["actions_status"] == "offline", doff
print("  PASS  ubj-today.py authenticated online, backlog board, slow-optional, 401, and offline paths")
print("  PASS  ubj-today.py allowed_actions: permitted, denied, halted, malformed, unsupported-schema, unavailable, 401, offline; GET-only")
PY

printf '%d passed, %d failed\n' "$pass" "$fail"
exit "$fail"
