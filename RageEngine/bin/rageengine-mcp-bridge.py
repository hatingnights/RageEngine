"""stdio transport for RageEngine's local MCP endpoint.

Reads JSON-RPC messages from stdin, sends each to http://127.0.0.1:<port>/mcp and writes the
answers (and progress notifications) to stdout. The token comes from RAGEENGINE_MCP_TOKEN or,
without it, from the session file the running server writes, so a client configuration does not
change when the server restarts.
"""
import argparse
import base64
import http.client
import json
import os
import socket
import sys
import threading
import urllib.parse

MAX_MESSAGE = 1024 * 1024            # one request
MAX_RESPONSE = 32 * 1024 * 1024      # everything received for one request
MAX_PARALLEL = 8
DEFAULT_URL = "http://127.0.0.1:18337/mcp"
MODERN_VERSION = "2026-07-28"
VERSION_META = "io.modelcontextprotocol/protocolVersion"
NAMED_METHODS = {"tools/call": "name", "resources/read": "uri", "prompts/get": "name"}

_write_lock = threading.Lock()


def emit(message):
    text = json.dumps(message, ensure_ascii=False, separators=(",", ":"))
    with _write_lock:
        sys.stdout.write(text + "\n")
        sys.stdout.flush()


def error(request_id, code, message):
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


def note(text):
    print("rageengine-mcp-bridge: " + text, file=sys.stderr, flush=True)


def loopback_port(url):
    """The port of a local MCP endpoint, or None when the URL is anything else."""
    try:
        parsed = urllib.parse.urlsplit(url)
        port = parsed.port
    except ValueError:
        return None
    if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1" or parsed.path != "/mcp"
            or parsed.username or parsed.password or parsed.query or parsed.fragment or not port):
        return None
    return port


def header_value(value):
    """A header value as the protocol wants it: plain when it can be, else =?base64?...?=."""
    plain = (all(32 <= ord(c) < 127 for c in value) and value == value.strip()
             and not (value.startswith("=?base64?") and value.endswith("?=")))
    if plain:
        return value
    return "=?base64?" + base64.b64encode(value.encode("utf-8")).decode("ascii") + "?="


class Unavailable(Exception):
    pass


class Endpoint:
    """Where the server is and which token it takes now."""

    def __init__(self, url, token, session_file):
        self.url = url
        self.token = token
        self.session_file = session_file

    def current(self):
        if self.token:
            return loopback_port(self.url or DEFAULT_URL), self.token
        try:
            with open(self.session_file, "r", encoding="utf-8-sig") as handle:
                session = json.load(handle)
            url, token = session["url"], session["token"]
        except (OSError, ValueError, KeyError, TypeError):
            raise Unavailable("The RageEngine MCP server is not running (MCP menu > Start MCP Server)")
        port = loopback_port(url) if isinstance(url, str) else None
        if port is None or not isinstance(token, str) or not token.isalnum():
            raise Unavailable("The RageEngine session file is not usable")
        if self.url and loopback_port(self.url) != port:
            raise Unavailable("The running RageEngine server is on port %d, not the configured one" % port)
        return port, token


class Call:
    def __init__(self):
        self.lock = threading.Lock()
        self.socket = None
        self.cancelled = False

    def attach(self, sock):
        with self.lock:
            if self.cancelled:
                raise Unavailable("cancelled")
            self.socket = sock

    def cancel(self):
        with self.lock:
            self.cancelled = True
            sock = self.socket
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)     # wakes the reading thread
            except OSError:
                pass


class Bridge:
    def __init__(self, endpoint, timeout):
        self.endpoint = endpoint
        self.timeout = timeout
        self.legacy_version = None    # negotiated by initialize
        self.calls = {}
        self.calls_lock = threading.Lock()
        self.slots = threading.BoundedSemaphore(MAX_PARALLEL)
        self.threads = []

    def headers(self, message, token):
        headers = {"Content-Type": "application/json", "Authorization": "Bearer " + token,
                   "Accept": "application/json, text/event-stream"}
        params = message.get("params")
        meta = params.get("_meta") if isinstance(params, dict) else None
        version = meta.get(VERSION_META) if isinstance(meta, dict) else None
        if isinstance(version, str):
            method = message["method"]
            headers["MCP-Protocol-Version"] = header_value(version)
            headers["Mcp-Method"] = header_value(method)
            name = params.get(NAMED_METHODS.get(method, ""))
            if isinstance(name, str):
                headers["Mcp-Name"] = header_value(name)
        elif self.legacy_version and message.get("method") != "initialize":
            headers["MCP-Protocol-Version"] = self.legacy_version
        return headers

    def exchange(self, message, payload, call, on_message):
        """Sends one message. on_message gets every JSON object the server answers with.
        Returns the HTTP status."""
        port, token = self.endpoint.current()
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=self.timeout)
        response = None
        try:
            connection.request("POST", "/mcp", payload, self.headers(message, token))
            # taken now: getresponse drops it from the connection when the server closes after replying
            call.attach(connection.sock)
            response = connection.getresponse()
            kind = (response.getheader("Content-Type") or "").split(";")[0].strip().lower()
            received = 0
            if kind == "text/event-stream":
                data = []
                while True:
                    line = response.readline(MAX_RESPONSE + 1)
                    received += len(line)
                    if received > MAX_RESPONSE:
                        raise ValueError("Response exceeds transport limit")
                    text = line.rstrip(b"\r\n")
                    if text.startswith(b"data:"):
                        data.append(text[5:].lstrip(b" "))
                    elif not text and data:
                        on_message(json.loads(b"\n".join(data)))
                        data = []
                    if not line:
                        break
            else:
                raw = response.read(MAX_RESPONSE + 1)
                if len(raw) > MAX_RESPONSE:
                    raise ValueError("Response exceeds transport limit")
                if raw.strip():
                    try:
                        body = json.loads(raw)
                    except ValueError:
                        if response.status < 400:
                            raise
                        body = None
                    if body is not None:
                        on_message(body)
            return response.status
        finally:
            if response is not None:
                response.close()
            connection.close()

    def forward(self, message, payload, call):
        """Handles one request: emits the server's answer, or an error of our own."""
        request_id = message["id"]
        answered = []

        def deliver(reply):
            if call.cancelled or not isinstance(reply, dict):
                return
            if "method" in reply and "id" not in reply:
                emit(reply)                                  # progress
                return
            if "result" not in reply and "error" not in reply:
                return
            if reply.get("id") is None:                      # refused before the id was read
                reply = dict(reply, id=request_id)
            if reply.get("id") != request_id:
                return
            if message["method"] == "initialize" and isinstance(reply.get("result"), dict):
                version = reply["result"].get("protocolVersion")
                if isinstance(version, str) and version.isascii():
                    self.legacy_version = version
            answered.append(True)
            emit(reply)

        try:
            status = self.exchange(message, payload, call, deliver)
            if status == 401 and not self.endpoint.token and not call.cancelled and not answered:
                status = self.exchange(message, payload, call, deliver)   # the server restarted meanwhile
            if not answered and not call.cancelled:
                text = "The server refused the token" if status == 401 else "HTTP %d from the server" % status
                emit(error(request_id, -32000, text))
        except Unavailable as problem:
            if not call.cancelled:
                emit(error(request_id, -32000, str(problem)))
        except (OSError, ValueError, http.client.HTTPException) as problem:
            if not call.cancelled:
                note("request failed: %s" % type(problem).__name__)
                emit(error(request_id, -32000, "Local transport failed"))

    def notify(self, message, payload):
        try:
            self.exchange(message, payload, Call(), lambda reply: None)
        except (Unavailable, OSError, ValueError, http.client.HTTPException) as problem:
            note("notification not delivered: %s" % type(problem).__name__)

    def cancel(self, message, payload):
        params = message.get("params")
        key = json.dumps(params.get("requestId")) if isinstance(params, dict) else None
        with self.calls_lock:
            entry = self.calls.get(key)
        if entry is None:
            return
        call, modern = entry
        if not modern:
            # an old-style server does not take a closed connection as a cancel
            self.notify(message, payload)
        call.cancel()

    def run_request(self, key, message, payload, call):
        try:
            self.forward(message, payload, call)
        finally:
            with self.calls_lock:
                if self.calls.get(key, (None,))[0] is call:
                    del self.calls[key]
            self.slots.release()

    def handle(self, line):
        try:
            if len(line) > MAX_MESSAGE:
                raise ValueError("Message too large")
            message = json.loads(line)
        except (UnicodeError, ValueError, RecursionError):
            emit(error(None, -32700, "Invalid JSON message"))
            return
        if (not isinstance(message, dict) or message.get("jsonrpc") != "2.0"
                or not isinstance(message.get("method"), str)):
            # a client's response to us: we never ask anything
            if not (isinstance(message, dict) and ("result" in message or "error" in message)):
                emit(error(None, -32600, "Invalid request"))
            return
        payload = line.strip()
        if "id" not in message:
            if message["method"] == "notifications/cancelled":
                self.cancel(message, payload)
            else:
                self.notify(message, payload)
            return
        params = message.get("params")
        meta = params.get("_meta") if isinstance(params, dict) else None
        modern = isinstance(meta, dict) and VERSION_META in meta
        call = Call()
        key = json.dumps(message["id"])
        if message["method"] == "initialize":
            self.forward(message, payload, call)             # later messages depend on the answer
            return
        self.slots.acquire()
        with self.calls_lock:
            self.calls[key] = (call, modern)
        thread = threading.Thread(target=self.run_request, args=(key, message, payload, call), daemon=True)
        self.threads = [t for t in self.threads if t.is_alive()]
        self.threads.append(thread)
        thread.start()

    def run(self, stream):
        while True:
            line = stream.readline(MAX_MESSAGE + 1)
            if not line:
                break
            if len(line) > MAX_MESSAGE and not line.endswith(b"\n"):
                while line and not line.endswith(b"\n"):     # skip the rest of the oversized line
                    line = stream.readline(MAX_MESSAGE)
                emit(error(None, -32700, "Invalid JSON message"))
                continue
            if line.strip():
                self.handle(line)
        for thread in self.threads:
            thread.join(self.timeout + 5)

    def health(self):
        message = {"jsonrpc": "2.0", "id": "health", "method": "server/discover", "params": {"_meta": {
            VERSION_META: MODERN_VERSION,
            "io.modelcontextprotocol/clientCapabilities": {},
            "io.modelcontextprotocol/clientInfo": {"name": "rageengine-mcp-bridge", "version": "3"}}}}
        replies = []
        try:
            status = self.exchange(message, json.dumps(message).encode("utf-8"), Call(), replies.append)
        except (Unavailable, OSError, ValueError, http.client.HTTPException) as problem:
            note("health check failed: %s" % problem)
            return 1
        if status != 200 or not replies or "result" not in replies[0]:
            note("health check failed: HTTP %d" % status)
            return 1
        print(json.dumps(replies[0]["result"]), file=sys.stderr)
        return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("legacy_url", nargs="?")
    parser.add_argument("--url")
    parser.add_argument("--timeout", type=float, default=120)
    parser.add_argument("--health", action="store_true")
    parser.add_argument("--session-file", help="default: %%LOCALAPPDATA%%\\RageEngine\\mcp-session.json")
    args = parser.parse_args()
    url = args.url or args.legacy_url
    if (url and loopback_port(url) is None) or not 0 < args.timeout <= 600:
        parser.error("Expected a local HTTP MCP endpoint and timeout in (0, 600].")
    token = os.environ.get("RAGEENGINE_MCP_TOKEN")
    session_file = args.session_file or os.path.join(os.environ.get("LOCALAPPDATA", ""), "RageEngine",
                                                     "mcp-session.json")
    # MCP stdio is UTF-8 with LF; a Windows pipe would otherwise get the ANSI code page
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    bridge = Bridge(Endpoint(url, token, session_file), args.timeout)
    if args.health:
        return bridge.health()
    bridge.run(sys.stdin.buffer)
    return 0


if __name__ == "__main__":
    sys.exit(main())
