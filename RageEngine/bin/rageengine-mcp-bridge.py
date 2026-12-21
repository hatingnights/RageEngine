import sys
import urllib.request

MCP_URL = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:18337/mcp"

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    req = urllib.request.Request(
        MCP_URL,
        data=line.encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            sys.stdout.write(resp.read().decode("utf-8") + "\n")
            sys.stdout.flush()
    except Exception as exc:
        sys.stderr.write(f"RageEngine MCP bridge error: {exc}\n")
        sys.stderr.flush()
