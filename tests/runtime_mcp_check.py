"""Protocol checks against a live RageEngine MCP server (token in RAGE_TEST_TOKEN)."""
import json, os, sys, threading, urllib.request, urllib.error

URL = 'http://127.0.0.1:18337/mcp'
TOK = os.environ['RAGE_TEST_TOKEN']
fails = 0


def post(body, token=TOK, headers=None, raw=None):
    h = {'Content-Type': 'application/json'}
    if token:
        h['Authorization'] = 'Bearer ' + token
    h.update(headers or {})
    data = raw if raw is not None else json.dumps(body).encode()
    req = urllib.request.Request(URL, data=data, headers=h, method='POST')
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            t = r.read().decode()
            return r.status, (json.loads(t) if t else None)
    except urllib.error.HTTPError as e:
        t = e.read().decode()
        try:
            return e.code, json.loads(t)
        except Exception:
            return e.code, t


def check(name, cond, extra=''):
    global fails
    print(('ok   ' if cond else 'FAIL ') + name + (' ' + str(extra) if not cond else ''))
    if not cond:
        fails += 1


def call(name, args=None, rid=2):
    return post({'jsonrpc': '2.0', 'id': rid, 'method': 'tools/call', 'params': {'name': name, 'arguments': args or {}}})


s, r = post({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-03-26', 'clientInfo': {'name': 'runtime-check'}}})
check('initialize negotiates version', s == 200 and r['result']['protocolVersion'] == '2025-03-26', r)
s, r = post({'jsonrpc': '2.0', 'method': 'notifications/initialized'})
check('notification gets 202 and no body', s == 202, (s, r))
check('no token -> 401', post({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}, token=None)[0] == 401)
check('wrong token -> 401', post({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}, token='0' * 64)[0] == 401)
check('Origin header -> 403', post({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}, headers={'Origin': 'http://evil.example'})[0] == 403)
s, r = post(None, raw=b'{not json')
check('malformed JSON -> JSON-RPC error', s == 200 and isinstance(r, dict) and 'error' in r, (s, r))
s, r = post({'jsonrpc': '2.0', 'id': 3, 'method': 'nope'})
check('unknown method -> -32601', r['error']['code'] == -32601, r)
s, r = post({'jsonrpc': '2.0', 'id': 4, 'method': 'tools/list'})
names = [t['name'] for t in r['result']['tools']]
check('read-only default lists only read tools', 'get_engine_info' in names and 'add_bookmark' not in names and 'analyze_pe_file' not in names, names)
s, r = call('get_engine_info')
check('get_engine_info structured', r['result']['structuredContent']['name'] == 'RageEngine', r)
s, r = call('add_bookmark', {'name': 'x', 'address': '0x1000'})
check('write denied by default', r['result'].get('isError') is True, r)
s, r = call('analyze_pe_file', {'path': 'C:\\Windows\\System32\\notepad.exe'})
check('analyze denied by default', r['result'].get('isError') is True, r)
s, r = call('inspect_buffer', {'hex': 'zz'})
check('inspect_buffer denied by default (needs analyze)', r['result'].get('isError') is True)
s, r = call('get_engine_info', {'bogus': 1})
check('unknown argument rejected', r.get('error', {}).get('code') == -32602, r)
s, r = call('no_such_tool')
check('unknown tool rejected', r.get('error', {}).get('code') == -32602, r)
s, r = call('open_process', {'pid': 4})
check('legacy process tool not reachable', r.get('error', {}).get('code') == -32602, r)
s, r = post(None, raw=b'x' * (1024 * 1024 + 10))
check('oversize body rejected', s in (413, 400) or (isinstance(r, dict) and 'error' in r), (s, str(r)[:80]))
res = []
def worker(i):
    res.append(call('get_engine_status', rid=100 + i)[0])
ts = [threading.Thread(target=worker, args=(i,)) for i in range(16)]
[t.start() for t in ts]; [t.join() for t in ts]
check('16 concurrent calls all 200', res.count(200) == 16, res)
s, r = call('get_tool_history', {'limit': 100})
dump = json.dumps(r)
check('token never appears in history', TOK not in dump)
check('history shows denied entries', any(i['status'] == 'denied' for i in r['result']['structuredContent']['items']))
print('FAILED' if fails else 'ALL PASS')
sys.exit(1 if fails else 0)
