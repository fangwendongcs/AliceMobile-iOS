#!/usr/bin/env python3
"""Opt-in actual URLSession HTTP check against an owned Alice synthetic fixture.

Never included in check-swift-logic.py. Does not start Alice, load .env,
accept user database paths, install dependencies, or use provider credentials.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--compile-only", action="store_true", help="Compile without making HTTP requests")
mode.add_argument("--check-guards", action="store_true", help="Check rejection against a temporary loopback test server only")
mode.add_argument("--check-transport", action="store_true", help="Exercise the app's default URLSession against owned loopback fixtures")
parser.add_argument("--base-url")
parser.add_argument("--ack-isolated-fixture", action="store_true")
args = parser.parse_args()
if args.compile_only or args.check_guards or args.check_transport:
    if args.base_url is not None or args.ack_isolated_fixture:
        parser.error("Standalone checks cannot be combined with a fixture address or acknowledgement")
else:
    if not args.ack_isolated_fixture or not args.base_url:
        parser.error("HTTP execution requires --base-url and --ack-isolated-fixture")
    match = re.fullmatch(r"http://127\.0\.0\.1:([1-9][0-9]{0,4})/?", args.base_url)
    if not match or int(match[1]) > 65535:
        parser.error("base-url must be http://127.0.0.1:PORT with a valid port from 1 to 65535")


def check_guards(executable, environment):
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from threading import Thread

    marker = "web-dialogue-v1"
    for name, status, identity in (("ordinary", 200, None), ("wrong-version", 200, marker + "-other"),
                                   ("unavailable", 503, marker), ("redirect", 307, marker)):
        observed = []

        class Handler(BaseHTTPRequestHandler):
            def respond(self):
                observed.append((self.command, self.path, "Authorization" in self.headers))
                self.send_response(status if len(observed) == 1 else 405)
                if identity:
                    self.send_header("X-Alice-Test-Fixture", identity)
                if status == 307:
                    self.send_header("Location", "/redirect-target")
                self.end_headers()

            do_GET = do_POST = do_PATCH = do_DELETE = respond

            def log_message(self, *args):
                pass

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            address = f"http://127.0.0.1:{server.server_port}/"
            thread = Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
            thread.start()
            try:
                run = subprocess.run([executable], env=dict(environment, ALICE_ISOLATED_BASE_URL=address),
                                     stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=20)
            finally:
                server.shutdown()
                thread.join()
        if (run.returncode != 1 or "assertion=ISOLATED_FIXTURE_REQUIRED" not in run.stdout
                or observed != [("GET", "/api/health", False)]):
            raise SystemExit(f"AL16_HTTP_GUARD_FAILED: {name}")
    print("AL16_HTTP_GUARDS_PASSED: ordinary, wrong version, non-2xx and redirect refused after one unauthenticated GET each.")


def check_transport(executable, environment):
    import json
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from threading import Event, Thread
    from urllib.parse import parse_qs, urlsplit
    from uuid import uuid4

    marker = "transport-v1-" + uuid4().hex
    sample = "alice-isolated-browser-fixture"
    health, dialogue = ("GET", "/api/health"), ("POST", "/api/dialogue")
    memory = ("GET", "/api/memory")
    edit, forget = ("PATCH", "/api/memory/1"), ("DELETE", "/api/memory/1")
    steps = [health, dialogue, memory, memory, edit, forget]
    cases = [(status, cross_port, step) for status in (301, 302, 303, 307, 308)
             for cross_port in (False, True) for step in steps]
    observed, errors = [], []
    started, disconnected = Event(), Event()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def respond(self):
            url = urlsplit(self.path)
            step = (self.command, url.path)
            if self.server is not origin or step not in steps:
                errors.append("unexpected destination")
                self.send_response(410)
                self.end_headers()
                return
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            expected = None if step == health else ["Bearer " + sample]
            if (self.headers.get_all("Authorization") != expected or "Cookie" in self.headers
                    or sample in self.path or sample.encode() in body):
                errors.append("access scope")
            if step == dialogue:
                payload = json.loads(body)
                route = payload.get("provider"), payload.get("model"), payload.get("options", {}).get("useMemory")
                if route != ("custom", "fixture", False):
                    errors.append("dialogue payload")
            if step in (edit, forget):
                payload = json.loads(body)
                if payload.get("expectedVersion") != "v1-" + "a" * 64 or ("content" in payload) != (step == edit):
                    errors.append("mutation body")
            index = len(observed) - 1
            observed.append(step)
            if index == -1 and step == health:
                self.send_response(200)
                self.send_header("X-Alice-Test-Fixture", marker)
            elif 0 <= index < len(cases):
                status, cross_port, wanted = cases[index]
                cursor = ["2"] if index % len(steps) == 3 else None
                if step != wanted or (step == memory and parse_qs(url.query).get("beforeId") != cursor):
                    errors.append("request order or pagination")
                self.send_response(status)
                self.send_header("Location", (destination if cross_port else "") + "/unexpected")
                self.send_header("Set-Cookie", "sample=ignored; Path=/")
            elif step == dialogue and not started.is_set():
                # Send only a prefix. The next health probe waits for this
                # barrier before Swift cancels, then checks EOF before exit.
                self.send_response(200)
                self.send_header("Content-Length", "100")
                self.end_headers()
                self.wfile.write(b'{')
                self.wfile.flush()
                started.set()
                self.connection.settimeout(5)
                try:
                    if not self.connection.recv(1):
                        disconnected.set()
                except ConnectionResetError:
                    disconnected.set()
                except TimeoutError:
                    errors.append("socket still open")
                return
            elif step == health:
                barrier = started if observed[len(cases) + 1:].count(health) == 1 else disconnected
                self.send_response(200 if barrier.wait(6) else 503)
            elif step == dialogue and disconnected.is_set():
                reply = {"reply_text": "synthetic recovery",
                         "meta": {"mode": "llm_only", "provider": "custom", "model": "fixture"}}
                data = json.dumps({"ok": True, "data": reply}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            else:
                errors.append("unexpected request")
                self.send_response(400)
            self.end_headers()

        do_GET = do_POST = do_PATCH = do_DELETE = respond

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as origin, ThreadingHTTPServer(("127.0.0.1", 0), Handler) as target:
        destination = f"http://127.0.0.1:{target.server_port}"
        env = dict(environment, ALICE_ISOLATED_BASE_URL=f"http://127.0.0.1:{origin.server_port}",
                   ALICE_TRANSPORT_FIXTURE=marker)
        threads = [Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
                   for server in (origin, target)]
        for thread in threads:
            thread.start()
        try:
            run = subprocess.run([executable], env=env, stdin=subprocess.DEVNULL, timeout=30)
        except subprocess.TimeoutExpired:
            raise SystemExit("AL14_TRANSPORT_TIMEOUT")
        finally:
            origin.shutdown()
            target.shutdown()
            for thread in threads:
                thread.join()
    tail = observed[len(cases) + 1:]
    if (run.returncode or errors or not disconnected.is_set() or len(tail) != 4
            or tail.count(health) != 2 or tail.count(dialogue) != 2):
        raise SystemExit(f"AL14_TRANSPORT_FAILED: requests={len(observed)} failures={sorted(set(errors))}")
    print(f"AL14_TRANSPORT_PASSED: {len(cases)} redirects refused, no follow-up requests, "
          "access scope, cancellation disconnect and synthetic recovery verified.")


root = Path(__file__).resolve().parents[1]
app = root / "AliceMobile/AliceMobile"
with tempfile.TemporaryDirectory(prefix="alice-http-interop-") as temporary:
    package = Path(temporary)
    source = package / "Sources/MemoryInterop"
    source.mkdir(parents=True)
    for folder in ("Models", "Services", "Stores", "ViewModels"):
        for item in (app / folder).glob("*.swift"):
            shutil.copyfile(item, source / item.name)
    shutil.copyfile(app / "Views/RiveAvatarStateMachine.swift", source / "RiveAvatarStateMachine.swift")
    avatar = (app / "Views/AvatarRendering.swift").read_text()
    values = avatar[avatar.index("enum AvatarRendererPreference:"):avatar.index("protocol AvatarRendering")]
    (source / "AvatarValues.swift").write_text("import Foundation\n" + values)
    shutil.copyfile(root / "scripts/integration/MemoryInterop.swift", source / "MemoryInterop.swift")
    (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "MemoryInterop", platforms: [.macOS(.v15)], targets: [
    .executableTarget(name: "MemoryInterop", swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")])
])
''')
    environment = {key: value for key, value in os.environ.items() if key in ("PATH", "HOME", "TMPDIR", "DEVELOPER_DIR", "SDKROOT")}
    environment.update(CLANG_MODULE_CACHE_PATH=str(package / "module-cache"),
                       SWIFTPM_MODULECACHE_OVERRIDE=str(package / "module-cache"))
    command = ["swift", "build", "--disable-sandbox", "--package-path", temporary,
               "--cache-path", str(package / "cache"), "--scratch-path", str(package / "build"),
               "-Xswiftc", "-module-cache-path", "-Xswiftc", str(package / "module-cache")]
    print("Building actual business sources; no iOS/Rive build or provider calls.", flush=True)
    try:
        compiled = subprocess.run(command, env=environment, timeout=180)
    except subprocess.TimeoutExpired:
        print("AL16_HTTP_FAILED: bounded compilation expired; no HTTP requests made.", flush=True)
        raise SystemExit(1)
    if compiled.returncode:
        raise SystemExit(compiled.returncode)
    if args.compile_only:
        print("AL16_HTTP_COMPILED: no HTTP requests made.", flush=True)
        raise SystemExit(0)
    executable = str(package / "build/debug/MemoryInterop")
    if args.check_guards:
        check_guards(executable, environment)
        raise SystemExit(0)
    if args.check_transport:
        check_transport(executable, environment)
        raise SystemExit(0)
    environment["ALICE_ISOLATED_BASE_URL"] = args.base_url
    try:
        result = subprocess.run([executable], env=environment, timeout=480)
        raise SystemExit(result.returncode)
    except subprocess.TimeoutExpired:
        print("AL16_HTTP_FAILED: bounded run expired; no automatic retry.", flush=True)
        raise SystemExit(1)
