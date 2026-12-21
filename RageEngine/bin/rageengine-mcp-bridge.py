"""Local stdio transport for RageEngine's diagnostic MCP endpoint."""
import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

MAX_MESSAGE = 1024 * 1024


def emit(message):
    print(json.dumps(message, ensure_ascii=False), flush=True)


def error(request_id, code, message):
    return {"jsonrpc": "2.0", "id": request_id,
            "error": {"code": code, "message": message}}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("legacy_url", nargs="?")
    parser.add_argument("--url")
    parser.add_argument("--timeout", type=float, default=15)
    parser.add_argument("--health", action="store_true")
    args = parser.parse_args()
    url = args.url or args.legacy_url or "http://127.0.0.1:18337/mcp"
    parsed = urllib.parse.urlsplit(url)
    if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1"
            or parsed.path != "/mcp" or parsed.username or parsed.password
            or parsed.query or parsed.fragment or not 0 < args.timeout <= 120):
        parser.error("Expected a local HTTP MCP endpoint and timeout in (0, 120].")
    token = os.environ.get("RAGEENGINE_MCP_TOKEN")
    if not token:
        parser.error("Set RAGEENGINE_MCP_TOKEN from the active server configuration.")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    headers = {"Content-Type": "application/json", "Authorization": "Bearer " + token}

    def exchange(payload=None):
        request = urllib.request.Request(url, data=payload, headers=headers,
                                         method="GET" if payload is None else "POST")
        with opener.open(request, timeout=args.timeout) as response:
            raw = response.read(MAX_MESSAGE + 1)
            if len(raw) > MAX_MESSAGE:
                raise ValueError("Response exceeds transport limit")
            return json.loads(raw) if raw else None

    if args.health:
        try:
            print(json.dumps(exchange()), file=sys.stderr)
            return 0
        except (OSError, ValueError):
            print("RageEngine health check failed", file=sys.stderr)
            return 1
    for line in sys.stdin.buffer:
        if not line.strip():
            continue
        try:
            if len(line) > MAX_MESSAGE:
                raise ValueError("Message too large")
            request = json.loads(line)
        except (UnicodeError, ValueError):
            emit(error(None, -32700, "Invalid JSON message"))
            continue
        if not isinstance(request, dict) or request.get("jsonrpc") != "2.0" or not isinstance(request.get("method"), str):
            emit(error(None, -32600, "Invalid request"))
            continue
        notification = "id" not in request
        try:
            result = exchange(line)
            if not notification:
                if not isinstance(result, dict) or result.get("id") != request["id"]:
                    raise ValueError("Unexpected response")
                emit(result)
        except (OSError, ValueError):
            print("RageEngine transport request failed", file=sys.stderr)
            if not notification:
                emit(error(request["id"], -32000, "Local transport failed"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
