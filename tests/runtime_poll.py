"""Keeps a running MCP server busy until it goes away (token in RAGE_TEST_TOKEN).
Creates the file named by the second argument at the first answer, so the test knows the client is
talking. Prints how many requests were answered."""
import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request

URL = sys.argv[1]
TALKING = sys.argv[2]
TOKEN = os.environ['RAGE_TEST_TOKEN']
BODY = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
                   'params': {'name': 'export_analysis', 'arguments': {}}}).encode()
answered = 0
lock = threading.Lock()


def worker():
    global answered
    headers = {'Authorization': 'Bearer ' + TOKEN, 'Content-Type': 'application/json'}
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        try:
            with opener.open(urllib.request.Request(URL, data=BODY, headers=headers, method='POST'), timeout=5) as r:
                r.read()
        except urllib.error.HTTPError as problem:
            if problem.code != 429:
                return
            time.sleep(0.02)     # the rate limit: keep the pressure on
            continue
        except OSError:
            return   # the server is gone
        with lock:
            answered += 1
            if answered == 1:
                open(TALKING, 'w').close()


threads = [threading.Thread(target=worker) for _ in range(4)]
for t in threads:
    t.start()
for t in threads:
    t.join()
print(answered)
