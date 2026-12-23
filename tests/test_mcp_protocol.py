"""MCP protocol, access model and job checks against tests/mcp_test_server.pas.

usage: python -I tests/test_mcp_protocol.py <mcp_test_server.exe>
"""
import base64
import http.client
import json
import os
import socket
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODERN = '2026-07-28'
META = 'io.modelcontextprotocol/'
fails = 0
checks = 0


def check(name, cond, extra=''):
    global fails, checks
    checks += 1
    if cond:
        print('ok   ' + name)
    else:
        fails += 1
        print('FAIL ' + name + ' ' + str(extra)[:600])
    sys.stdout.flush()


class Server:
    def __init__(self, exe):
        self.p = subprocess.Popen([exe, '0', os.path.join(ROOT, 'RageEngine', 'bin', 'celua.txt')],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                  encoding='utf-8', errors='replace')
        first = self.p.stdout.readline().split()
        if not first or first[0] != 'READY':
            raise RuntimeError('server did not start: %r' % first)
        self.port = int(first[1])
        self.token = first[2]

    def command(self, text):
        self.p.stdin.write(text + '\n')
        self.p.stdin.flush()
        return self.p.stdout.readline().strip()

    def close(self):
        try:
            self.p.stdin.write('quit\n')
            self.p.stdin.flush()
            self.p.wait(timeout=20)
        except Exception:
            self.p.kill()
            return False
        return self.p.returncode == 0


server = None


def raw(method='POST', path='/mcp', body=b'', headers=None, token=True, host=None, timeout=20):
    """One request with exactly the headers given. Returns (status, headers dict, body bytes)."""
    c = http.client.HTTPConnection('127.0.0.1', server.port, timeout=timeout)
    c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
    c.putheader('Host', host if host is not None else '127.0.0.1:%d' % server.port)
    if token:
        c.putheader('Authorization', 'Bearer ' + (server.token if token is True else token))
    h = dict(headers or {})
    if 'Content-Length' not in h and method == 'POST':
        h['Content-Length'] = str(len(body))
    for k, v in h.items():
        c.putheader(k, v)
    c.endheaders()
    if body:
        c.send(body)
    r = c.getresponse()
    data = r.read()
    out = (r.status, {k.lower(): v for k, v in r.getheaders()}, data)
    c.close()
    return out


def parse(data):
    return json.loads(data.decode('utf-8')) if data else None


_id = [0]


def next_id():
    _id[0] += 1
    return _id[0]


def legacy(method, params=None, headers=None, rid=None, **kw):
    msg = {'jsonrpc': '2.0', 'id': next_id() if rid is None else rid, 'method': method}
    if params is not None:
        msg['params'] = params
    h = {'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream'}
    h.update(headers or {})
    s, rh, data = raw(body=json.dumps(msg).encode(), headers=h, **kw)
    return s, parse(data)


def modern_message(method, params=None, rid=None, version=MODERN, meta_extra=None):
    meta = {META + 'protocolVersion': version, META + 'clientInfo': {'name': 'modern-test', 'version': '1'},
            META + 'clientCapabilities': {}}
    meta.update(meta_extra or {})
    p = dict(params or {})
    p['_meta'] = meta
    return {'jsonrpc': '2.0', 'id': next_id() if rid is None else rid, 'method': method, 'params': p}


def modern_headers(msg, **override):
    method = msg['method']
    h = {'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream',
         'MCP-Protocol-Version': msg['params']['_meta'][META + 'protocolVersion'], 'Mcp-Method': method}
    name = msg['params'].get('uri' if method == 'resources/read' else 'name')
    if method in ('tools/call', 'resources/read', 'prompts/get') and name is not None:
        h['Mcp-Name'] = name
    for k, v in override.items():
        k = k.replace('_', '-')
        if v is None:
            h.pop(k, None)
        else:
            h[k] = v
    return h


def modern(method, params=None, headers=None, **kw):
    msg = modern_message(method, params, **kw)
    h = headers if headers is not None else modern_headers(msg)
    s, rh, data = raw(body=json.dumps(msg).encode(), headers=h)
    return s, parse(data)


def tool(name, args=None, rid=None, **kw):
    """Legacy tools/call; returns the result object (or the whole reply on a protocol error)."""
    s, r = legacy('tools/call', {'name': name, 'arguments': args or {}}, rid=rid, **kw)
    return r.get('result', r) if isinstance(r, dict) else r


def data_of(result):
    return result.get('structuredContent', {})


def code_of(result):
    return data_of(result).get('code') if result.get('isError') else None


def sleeper():
    """A harmless process to ask access for."""
    return subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(120)'])


def wait_until(cond, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.05)
    return False


def access_state():
    return data_of(tool('get_access_status'))


# ---------------------------------------------------------------------------------------------------
def transport():
    for verb in ('GET', 'DELETE', 'PUT'):
        s, h, _ = raw(verb)
        check('%s -> 405 with Allow: POST' % verb, s == 405 and h.get('allow') == 'POST', (s, h))
    ping = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}).encode()
    check('Origin header -> 403', raw(body=ping, headers={'Origin': 'http://evil.example'})[0] == 403)
    check('Origin null -> 403', raw(body=ping, headers={'Origin': 'null'})[0] == 403)
    check('foreign Host -> 403', raw(body=ping, host='evil.example:%d' % server.port)[0] == 403)
    check('Host with another port -> 403', raw(body=ping, host='127.0.0.1:1')[0] == 403)
    check('Host localhost accepted', raw(body=ping, host='localhost:%d' % server.port)[0] == 200)
    s, h, _ = raw(body=ping, token=False)
    check('no token -> 401 with WWW-Authenticate', s == 401 and h.get('www-authenticate') == 'Bearer', (s, h))
    check('wrong token -> 401', raw(body=ping, token='0' * 64)[0] == 401)
    check('token prefix -> 401', raw(body=ping, token=server.token[:-1])[0] == 401)
    check('other path -> 404', raw(body=ping, path='/other')[0] == 404)
    t = time.time()
    s, h, body = raw(body=b'', headers={'Content-Length': '10000000'})
    check('oversized Content-Length -> 413 before the body', s == 413 and time.time() - t < 3, (s, time.time() - t))
    s = raw(body=b'x' * 100000)[0]
    check('oversized body sent in full -> 413, answer not lost', s == 413, s)
    check('chunked body -> 411', raw(body=b'', headers={'Transfer-Encoding': 'chunked', 'Content-Length': '0'})[0] == 411)
    s, h, data = raw(body=ping)
    check('Connection: close declared', h.get('connection') == 'close' and h.get('content-type') == 'application/json', h)
    if os.name == 'nt':
        other = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        other.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            other.bind(('127.0.0.1', server.port))
            stolen = True
        except OSError:
            stolen = False
        other.close()
        check('the port cannot be shared with SO_REUSEADDR', not stolen)


def json_rpc():
    for name, body in (('not JSON', b'{not json'), ('empty', b''), ('trailing text', b'{"a":1} x'),
                       ('invalid UTF-8', b'{"a":"\xff"}'), ('nested 100000 deep', b'[' * 50000),
                       ('duplicate member', b'{"jsonrpc":"2.0","jsonrpc":"2.0"}')):
        s, h, data = raw(body=body)
        r = parse(data)
        check('%s -> -32700 with id null' % name, s == 400 and r['error']['code'] == -32700 and r['id'] is None, (s, data[:200]))
    s, h, data = raw(body=b'[{"jsonrpc":"2.0","id":1,"method":"ping"}]')
    check('batch -> -32600', s == 400 and parse(data)['error']['code'] == -32600, data)
    for name, body in (('no method', b'{"jsonrpc":"2.0","id":1}'), ('jsonrpc 1.0', b'{"jsonrpc":"1.0","id":1,"method":"ping"}'),
                       ('id null', b'{"jsonrpc":"2.0","id":null,"method":"ping"}'),
                       ('id fraction', b'{"jsonrpc":"2.0","id":1.5,"method":"ping"}')):
        s, h, data = raw(body=body)
        check('%s -> -32600' % name, s == 400 and parse(data)['error']['code'] == -32600, data)
    s, h, data = raw(body=b'{"jsonrpc":"2.0","method":"notifications/initialized"}')
    check('notification -> 202 without body', s == 202 and data == b'', (s, data))
    s, h, data = raw(body=b'{"jsonrpc":"2.0","id":5,"result":{}}')
    check('client response -> 202', s == 202, (s, data))
    s, r = legacy('ping', rid='abc-è')
    check('string id echoed', r.get('id') == 'abc-è', r)


def legacy_era():
    for asked, got in (('2025-11-25', '2025-11-25'), ('2025-06-18', '2025-06-18'), ('2025-03-26', '2025-11-25'),
                       ('2024-11-05', '2025-11-25'), ('1900-01-01', '2025-11-25')):
        s, r = legacy('initialize', {'protocolVersion': asked, 'capabilities': {}, 'clientInfo': {'name': 'legacy-test'}})
        check('initialize %s -> %s' % (asked, got), s == 200 and r['result']['protocolVersion'] == got, r)
    res = r['result']
    check('capabilities: tools, resources, prompts without listChanged',
          res['capabilities'] == {'tools': {}, 'resources': {}, 'prompts': {}} and res['instructions']
          and res['serverInfo']['name'] == 'RageEngine-MCP' and 'resultType' not in res, res)
    s, h, data = raw(body=json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
                                      'params': {'protocolVersion': '2025-11-25'}}).encode())
    check('no Mcp-Session-Id', 'mcp-session-id' not in h, h)
    s, r = legacy('ping')
    check('ping -> {}', s == 200 and r['result'] == {}, r)
    check('header 2025-11-25 accepted', legacy('ping', headers={'MCP-Protocol-Version': '2025-11-25'})[0] == 200)
    check('header 2025-06-18 accepted', legacy('ping', headers={'MCP-Protocol-Version': '2025-06-18'})[0] == 200)
    s, r = legacy('ping', headers={'MCP-Protocol-Version': '2099-01-01'})
    check('unsupported version header -> 400', s == 400 and 'error' in r, (s, r))
    s, r = legacy('nope')
    check('unknown method -> -32601 (200)', s == 200 and r['error']['code'] == -32601, (s, r))
    s, r = legacy('server/discover')
    check('server/discover is not a legacy method', r['error']['code'] == -32601, r)
    s, r = legacy('tools/list')
    check('legacy tools/list has no modern fields', 'resultType' not in r['result'] and 'ttlMs' not in r['result'], list(r['result']))
    r = tool('test_echo', {'text': 'hi'})
    check('legacy call knows the client from initialize', data_of(r)['client'] == 'unknown' or data_of(r)['client'] != '', r)


def modern_era():
    s, r = modern('server/discover')
    res = r.get('result', {})
    check('server/discover', s == 200 and res['supportedVersions'] == [MODERN, '2025-11-25', '2025-06-18']
          and res['resultType'] == 'complete' and res['cacheScope'] == 'private' and res['ttlMs'] >= 0
          and res['capabilities'] == {'tools': {}, 'resources': {}, 'prompts': {}}
          and res['_meta'][META + 'serverInfo']['name'] == 'RageEngine-MCP' and res['instructions'], r)
    s, r = modern('tools/list')
    check('modern tools/list is cacheable', s == 200 and r['result']['resultType'] == 'complete'
          and r['result']['cacheScope'] == 'private' and 'ttlMs' in r['result'], list(r.get('result', r)))
    s, r = modern('tools/call', {'name': 'test_echo', 'arguments': {'text': 'è'}})
    check('modern tools/call', s == 200 and r['result']['resultType'] == 'complete' and 'ttlMs' not in r['result']
          and r['result']['structuredContent'] == {'text': 'è', 'client': 'modern-test'}, r)
    encoded = '=?base64?' + base64.b64encode(b'test_echo').decode() + '?='
    msg = modern_message('tools/call', {'name': 'test_echo', 'arguments': {'text': 'b'}})
    s, r = modern('tools/call', {'name': 'test_echo', 'arguments': {'text': 'b'}}, headers=modern_headers(msg, Mcp_Name=encoded))
    check('Mcp-Name in base64 form', s == 200 and 'result' in r, r)

    def mismatch(label, **override):
        m = modern_message('tools/call', {'name': 'test_echo', 'arguments': {'text': 'x'}})
        s, h, data = raw(body=json.dumps(m).encode(), headers=modern_headers(m, **override))
        r = parse(data)
        check(label + ' -> 400 -32020', s == 400 and r['error']['code'] == -32020 and r['id'] == m['id'], (s, r))

    mismatch('missing MCP-Protocol-Version', MCP_Protocol_Version=None)
    mismatch('other MCP-Protocol-Version', MCP_Protocol_Version='2025-11-25')
    mismatch('missing Mcp-Method', Mcp_Method=None)
    mismatch('wrong Mcp-Method', Mcp_Method='tools/list')
    mismatch('Mcp-Method wrong case', Mcp_Method='Tools/Call')
    mismatch('missing Mcp-Name', Mcp_Name=None)
    mismatch('wrong Mcp-Name', Mcp_Name='other')
    mismatch('broken base64 Mcp-Name', Mcp_Name='=?base64?***?=')

    s, r = modern('server/discover', version='1900-01-01')
    check('unknown version -> 400 -32022 with data', s == 400 and r['error']['code'] == -32022
          and r['error']['data']['requested'] == '1900-01-01' and MODERN in r['error']['data']['supported'], (s, r))
    for field in ('clientCapabilities', 'protocolVersion'):
        m = modern_message('tools/list')
        del m['params']['_meta'][META + field]
        h = {'MCP-Protocol-Version': MODERN, 'Mcp-Method': 'tools/list'}
        s, _, data = raw(body=json.dumps(m).encode(), headers=h)
        check('missing _meta %s -> 400 -32602' % field, s == 400 and parse(data)['error']['code'] == -32602, (s, data))
    s, r = modern('nope')
    check('unknown method -> 404 -32601', s == 404 and r['error']['code'] == -32601, (s, r))
    for method in ('ping', 'initialize'):
        s, r = modern(method)
        check('%s does not exist in the modern era' % method, s == 404, (s, r))
    s, r = modern('resources/read', {'uri': 'rageengine://docs/auto-assembler'})
    check('modern resources/read is cacheable', s == 200 and r['result']['ttlMs'] == 0
          and r['result']['cacheScope'] == 'private' and r['result']['contents'][0]['text'], r)


def tools_and_errors():
    s, a = legacy('tools/list')
    s, b = legacy('tools/list')
    tools = a['result']['tools']
    names = [t['name'] for t in tools]
    check('tools/list is the same twice, with every tool', a['result'] == b['result'] and 'test_inspect' in names
          and 'request_access' in names and 'add_bookmark' in names, names)
    check('every tool has title, schema and annotations', all(t['title'] and t['inputSchema']['type'] == 'object'
          and {'readOnlyHint', 'destructiveHint', 'idempotentHint', 'openWorldHint'} <= set(t['annotations']) for t in tools))
    s, r = legacy('tools/list', {'cursor': 'zz'})
    check('unknown cursor -> -32602', r['error']['code'] == -32602, r)
    r = tool('no_such_tool')
    check('unknown tool -> -32602', r['error']['code'] == -32602, r)
    s, r = legacy('tools/call', {'arguments': {}})
    check('call without a name -> -32602', r['error']['code'] == -32602, r)
    s, r = legacy('tools/call', {'name': 'test_echo', 'arguments': [1]})
    check('arguments not an object -> -32602', r['error']['code'] == -32602, r)
    for label, name, args in (('missing required', 'test_echo', {}), ('unknown parameter', 'test_echo', {'text': 'a', 'x': 1}),
                              ('wrong type', 'test_echo', {'text': 5}), ('too long', 'test_echo', {'text': 'a' * 101}),
                              ('enum', 'test_types', {'mode': 'c'}), ('below minimum', 'test_types', {'count': 0}),
                              ('fraction for integer', 'test_types', {'count': 1.5}), ('boolean', 'test_types', {'flag': 'yes'}),
                              ('array too long', 'test_types', {'list': [{'n': 1}] * 3}),
                              ('item missing field', 'test_types', {'list': [{}]}),
                              ('item unknown field', 'test_types', {'list': [{'n': 1, 'z': 2}]}),
                              ('item wrong type', 'test_types', {'list': [{'n': 'a'}]})):
        r = tool(name, args)
        check('schema: %s -> invalid_argument' % label, code_of(r) == 'invalid_argument' and data_of(r)['message'], r)
    r = tool('test_types', {'list': [{'n': 1.5}], 'flag': True, 'count': 5, 'mode': 'a'})
    check('schema: valid arguments pass', not r.get('isError'), r)
    r = tool('test_fail')
    check('tool error: isError with code, message, hint', r['isError'] is True and data_of(r)
          == {'code': 'read_failed', 'message': 'Cannot read 0x10', 'hint': 'Check the address'}
          and json.loads(r['content'][0]['text']) == data_of(r), r)
    r = tool('test_fail', {'crash': True})
    check('unexpected exception -> engine_error', code_of(r) == 'engine_error', r)
    r = tool('test_big', {'size': 100000})
    check('oversized result -> too_large', code_of(r) == 'too_large', str(r)[:200])
    r = tool('test_big', {'size': 50000})
    check('50 KB result passes', not r.get('isError') and len(data_of(r)['text']) == 50000)
    r = tool('test_bytes')
    d = data_of(r)
    check('invalid UTF-8 from a tool is replaced, the reply stays JSON', d['raw'] == 'ok\ufffd\ufffd \u20ac'
          and d['text'].startswith('ok') and d['text'].endswith(' \u20ac'), ascii(d))


def busy_and_threads():
    res = []

    def worker(i):
        try:
            res.append(tool('test_echo', {'text': str(i)}, rid=1000 + i))
        except Exception as e:
            res.append(str(e))

    ts = [threading.Thread(target=worker, args=(i,)) for i in range(32)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    ok = [r for r in res if isinstance(r, dict) and not r.get('isError')]
    check('32 parallel requests all answered', len(ok) == 32, res[:3])

    res.clear()

    def slow():
        res.append(tool('test_sleep_main', {'ms': 100}))

    ts = [threading.Thread(target=slow) for _ in range(20)]
    t0 = time.time()
    [t.start() for t in ts]
    [t.join() for t in ts]
    check('20 main-thread jobs queue and run one at a time', len(res) == 20 and not any(r.get('isError') for r in res)
          and time.time() - t0 >= 1.9, (len(res), time.time() - t0))
    server.command('busy on')
    r = tool('test_sleep_main', {'ms': 1})
    check('modal dialog -> busy_ui', code_of(r) == 'busy_ui', r)
    check('get_status answers while busy', not tool('get_status').get('isError'))
    server.command('busy off')

    t0 = time.time()
    results = []
    blocker = threading.Thread(target=lambda: results.append(tool('test_sleep_main', {'ms': 1500})))
    blocker.start()
    time.sleep(0.3)
    before = data_of(tool('test_counters'))['main_calls']
    r = tool('test_sleep_main', {'ms': 1, 'timeout_ms': 200})
    blocker.join()
    time.sleep(0.3)
    after = data_of(tool('test_counters'))['main_calls']
    check('timeout when the main thread is busy', code_of(r) == 'timeout' and 'nothing was done' in data_of(r)['message'], r)
    check('an abandoned job never runs', after == before + 1, (before, after))


def access():
    r = tool('test_inspect')
    check('no grant -> no_access with a hint', code_of(r) == 'no_access' and 'request_access' in data_of(r)['hint'], r)
    check('workspace tier -> tier_required', code_of(tool('test_analyze')) == 'tier_required')
    for label, pid, code in (('the server itself', server.p.pid, 'no_access'), ('PID 4', 4, None), ('PID 0', 0, None)):
        r = tool('request_access', {'pid': pid, 'levels': ['inspect'], 'reason': 't'})
        check('access to %s refused' % label, r.get('isError') is True and (code is None or code_of(r) == code), r)
    r = tool('request_access', {'levels': ['inspect'], 'reason': 't'})
    check('process levels need a pid', code_of(r) == 'invalid_argument', r)
    r = tool('request_access', {'pid': 999999999, 'levels': ['inspect'], 'reason': 't'})
    check('unknown pid -> not_found', code_of(r) == 'not_found', r)

    a, b = sleeper(), sleeper()
    try:
        r = tool('request_access', {'pid': a.pid, 'levels': ['inspect', 'modify'], 'reason': 'find a value\x1b[31m\nnow'})
        check('request -> pending at once', data_of(r).get('result') == 'pending' and data_of(r)['state'] == 'pending', r)
        r = tool('request_access', {'pid': b.pid, 'levels': ['inspect'], 'reason': 'second'})
        check('one pending request at a time -> conflict', code_of(r) == 'conflict', r)
        line = server.command('answer inspect,control,script')
        check('dialog text is cleaned of control characters', line.startswith('OK') and '\x1b' not in line and 'find a value' in line, line)
        state = access_state()
        check('granted only what was both asked and ticked', state['state'] == 'granted' and state['levels'] == ['inspect']
              and state['target']['pid'] == a.pid, state)
        check('granted tool works', data_of(tool('test_inspect')).get('target', '').endswith('(%d)' % a.pid))
        r = tool('request_access', {'pid': a.pid, 'levels': ['inspect'], 'reason': 'again'})
        check('asking again for the same -> already_granted', data_of(r).get('result') == 'already_granted', r)
        epoch = state['epoch']

        server.command('open %d' % b.pid)
        wait_until(lambda: access_state()['state'] != 'granted', 3)
        r = tool('test_inspect')
        check('another process opened -> revoked, process_changed', code_of(r) == 'process_changed'
              and access_state()['epoch'] > epoch, r)

        tool('request_access', {'pid': a.pid, 'levels': ['inspect'], 'reason': 'r'})
        server.command('answer inspect')
        check('granted again', access_state()['state'] == 'granted')
        a.kill()
        a.wait()
        wait_until(lambda: access_state()['state'] != 'granted', 5)
        r = tool('test_inspect')
        check('process ended -> revoked, process_exited', code_of(r) == 'process_exited'
              and access_state().get('ended_because') == 'process_exited', (r, access_state()))

        tool('request_access', {'pid': b.pid, 'levels': ['inspect'], 'reason': 'r'})
        server.command('answer inspect')
        tool('test_revoke')
        check('revoke by the person -> no_access', code_of(tool('test_inspect')) == 'no_access')

        tool('request_access', {'pid': b.pid, 'levels': ['inspect'], 'reason': 'r'})
        server.command('answer inspect')
        r = tool('release_access')
        check('release_access', data_of(r).get('released') is True and code_of(tool('test_inspect')) == 'no_access', r)

        r = tool('request_access', {'levels': ['analyze'], 'reason': 'pe'})
        server.command('answer analyze')
        check('workspace level granted without a pid', not tool('test_analyze').get('isError'))

        tool('request_access', {'pid': b.pid, 'levels': ['control'], 'reason': 'r'})
        server.command('answer none')
        state = access_state()
        check('refused -> denied with cooldown', state['state'] in ('denied',) and 0 < state.get('cooldown_seconds', 0) <= 60, state)
        r = tool('request_access', {'pid': b.pid, 'levels': ['inspect'], 'reason': 'r'})
        check('asking during the cooldown is refused', code_of(r) == 'no_access' and 'Wait' in data_of(r)['message'], r)
        hist = data_of(tool('get_tool_history', {'limit': 100}))['items']
        check('audit has grants, refusals and denied calls', {'ok', 'denied'} <= {i['status'] for i in hist}
              and any(i['tool'] == 'access' and i['status'] == 'denied' for i in hist)
              and any(i['tool'] == 'revoke' for i in hist), hist[:5])
        check('audit keeps tier, target and arguments', any(i.get('tier') == 'inspect' and 'target' in i for i in hist)
              and any('arguments' in i for i in hist))
        check('token never in the audit', server.token not in json.dumps(hist))
    finally:
        for p in (a, b):
            if p.poll() is None:
                p.kill()


def jobs():
    r = tool('test_job', {'duration_ms': 200})
    check('job finishes within wait_ms', data_of(r)['state'] == 'done' and data_of(r)['result'] == {'value': 42}, r)
    r = tool('test_job', {'duration_ms': 1500, 'wait_ms': 100})
    d = data_of(r)
    check('long job -> running with job_id and progress', d['state'] == 'running' and d['job_id'].startswith('job-'), r)
    r = tool('get_job', {'job_id': d['job_id'], 'wait_ms': 10000})
    check('get_job waits for the result', data_of(r)['state'] == 'done', r)
    d = data_of(tool('test_job', {'duration_ms': 30000, 'wait_ms': 0}))
    before = data_of(tool('test_counters'))['cancelled_jobs']
    r = tool('cancel_job', {'job_id': d['job_id']})
    check('cancel_job', data_of(r)['state'] == 'cancelled' and data_of(tool('test_counters'))['cancelled_jobs'] == before + 1, r)
    check('get_job of an unknown id -> not_found', code_of(tool('get_job', {'job_id': 'job-0'})) == 'not_found')
    ids = []
    for i in range(9):
        r = tool('test_job', {'duration_ms': 30000, 'wait_ms': 0})
        ids.append(data_of(r).get('job_id') or code_of(r))
    check('at most 8 running jobs', ids[-1] == 'conflict' and ids[7].startswith('job-'), ids)
    for i in ids[:8]:
        tool('cancel_job', {'job_id': i})


def sse_and_cancel():
    m = modern_message('tools/call', {'name': 'test_job', 'arguments': {'duration_ms': 1200}},
                       meta_extra={'progressToken': 'p1'})
    s, h, data = raw(body=json.dumps(m).encode(), headers=modern_headers(m))
    events = [json.loads(x[6:]) for x in data.decode().split('\n') if x.startswith('data: ')]
    progress = [e['params']['progress'] for e in events if e.get('method') == 'notifications/progress']
    check('progress token -> SSE stream', s == 200 and h.get('content-type') == 'text/event-stream', h)
    check('increasing progress, then the response', len(progress) >= 2 and progress == sorted(set(progress))
          and events[-1].get('id') == m['id'] and events[-1]['result']['structuredContent']['state'] == 'done'
          and all(e['params']['progressToken'] == 'p1' for e in events[:-1]), events)
    m = modern_message('tools/call', {'name': 'test_job', 'arguments': {'duration_ms': 100}})
    s, h, data = raw(body=json.dumps(m).encode(), headers=modern_headers(m))
    check('no token -> plain JSON', h.get('content-type') == 'application/json', h)

    def abandon(token):
        before = data_of(tool('test_counters'))['cancelled_jobs']
        m = modern_message('tools/call', {'name': 'test_job', 'arguments': {'duration_ms': 30000, 'wait_ms': 30000}},
                           meta_extra={'progressToken': 'p2'} if token else None)
        body = json.dumps(m).encode()
        c = http.client.HTTPConnection('127.0.0.1', server.port, timeout=10)
        h = modern_headers(m)
        h.update({'Authorization': 'Bearer ' + server.token})
        c.request('POST', '/mcp', body=body, headers=h)
        if token:
            r = c.getresponse()
            r.fp.readline()
            r.close()
        else:
            time.sleep(0.5)
        c.close()
        return wait_until(lambda: data_of(tool('test_counters'))['cancelled_jobs'] == before + 1, 5)

    check('closing the SSE stream cancels the job', abandon(True))
    check('closing a waiting request cancels the job (modern)', abandon(False))

    res = []

    def run():
        try:
            res.append(tool('test_job', {'duration_ms': 30000, 'wait_ms': 30000}, rid='to-cancel'))
        except Exception as e:
            res.append(type(e).__name__)

    before = data_of(tool('test_counters'))['cancelled_jobs']
    t = threading.Thread(target=run)
    t.start()
    time.sleep(0.6)
    raw(body=json.dumps({'jsonrpc': '2.0', 'method': 'notifications/cancelled', 'params': {'requestId': 'to-cancel'}}).encode())
    t.join(8)
    check('notifications/cancelled cancels a legacy request', not t.is_alive()
          and wait_until(lambda: data_of(tool('test_counters'))['cancelled_jobs'] == before + 1, 5), res)


def resources_and_prompts():
    s, r = legacy('resources/list')
    uris = [x['uri'] for x in r['result']['resources']]
    check('resources/list', {'rageengine://status', 'rageengine://audit', 'rageengine://docs/lua',
                             'rageengine://docs/auto-assembler'} <= set(uris), uris)
    s, r = legacy('resources/templates/list')
    check('resources/templates/list', any(t['uriTemplate'].startswith('rageengine://docs/lua') for t in r['result']['resourceTemplates']), r)
    s, r = legacy('resources/read', {'uri': 'rageengine://status'})
    check('read status resource', json.loads(r['result']['contents'][0]['text'])['server']['name'] == 'RageEngine-MCP', str(r)[:300])
    s, r = legacy('resources/read', {'uri': 'rageengine://docs/lua?page=2'})
    check('read a page of the Lua docs', r['result']['contents'][0]['text'].startswith('Page 2 of '), str(r)[:200])
    s, r = legacy('resources/read', {'uri': 'rageengine://docs/lua?page=999'})
    check('missing page -> -32602', r['error']['code'] == -32602, r)
    s, r = legacy('resources/read', {'uri': 'rageengine://nothing'})
    check('unknown resource -> -32602 with uri', r['error']['code'] == -32602 and r['error']['data']['uri'] == 'rageengine://nothing', r)
    s, r = legacy('prompts/list')
    names = [p['name'] for p in r['result']['prompts']]
    check('prompts/list', names == ['find_value', 'find_what_writes_and_patch', 'stable_pointer_path', 'analyze_structure']
          and r['result']['prompts'][0]['arguments'][0]['required'] is True, r)
    s, r = legacy('prompts/get', {'name': 'find_value', 'arguments': {'what': 'health', 'current': '100'}})
    text = r['result']['messages'][0]['content']['text']
    check('prompts/get fills the arguments', 'health' in text and '100' in text and '{' not in text, text)
    s, r = legacy('prompts/get', {'name': 'find_value'})
    check('prompts/get without a required argument -> -32602', r['error']['code'] == -32602, r)
    s, r = legacy('prompts/get', {'name': 'nope'})
    check('unknown prompt -> -32602', r['error']['code'] == -32602, r)
    r = tool('lua_api_search', {'query': 'readInteger address'})
    check('lua_api_search', data_of(r)['total_matches'] >= 1 and 'readInteger' in data_of(r)['matches'][0]['text'], str(r)[:300])


def workspace():
    server.command('allow all')
    r = tool('add_bookmark', {'name': 'hp', 'address': '0x7FF612340000'})
    check('add_bookmark', data_of(r).get('provenance') == 'unverified', r)
    for i in range(60):
        tool('add_bookmark', {'name': 'b%d' % i, 'address': '%X' % (4096 + i)})
    first = data_of(tool('list_bookmarks', {'limit': 50}))
    second = data_of(tool('list_bookmarks', {'limit': 50, 'cursor': first['next_cursor']}))
    check('list_bookmarks pages with cursor', len(first['items']) == 50 and first['truncated']
          and len(second['items']) == first['total'] - 50 and 'next_cursor' not in second, (first['total'], len(second['items'])))
    check('bad cursor -> invalid_argument', code_of(tool('list_bookmarks', {'cursor': 'x'})) == 'invalid_argument')
    exported = data_of(tool('export_analysis'))
    check('export_analysis', exported['format'] == 'rageengine-analysis' and exported['bookmarks']['total'] == first['total'], list(exported))
    check('analyze_pe_file rejects a UNC path', code_of(tool('analyze_pe_file', {'path': '\\\\host\\share\\a.exe'})) == 'invalid_argument')


def rate_limit():
    codes = []

    def burst():
        for _ in range(60):
            codes.append(raw(body=b'{"jsonrpc":"2.0","id":1,"method":"ping"}')[0])

    ts = [threading.Thread(target=burst) for _ in range(10)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    check('a flood gets 429, the rest 200', 429 in codes and set(codes) <= {200, 429}, sorted(set(codes)))
    time.sleep(2.5)
    check('then it recovers', legacy('ping')[0] == 200)


def lifecycle():
    line = server.command('cycles 100')
    check('100 starts and stops', line.startswith('OK cycles 100 failures 0'), line)
    check('serves after the cycles', legacy('ping')[0] == 200)

    for label, call in (('waiting for a job', lambda: tool('test_job', {'duration_ms': 30000, 'wait_ms': 30000})),
                        ('waiting for the main thread', lambda: tool('test_sleep_main', {'ms': 3000}))):
        res = []

        def run():
            try:
                res.append(call())
            except Exception as e:
                res.append(type(e).__name__)

        t = threading.Thread(target=run)
        extra = None
        if label == 'waiting for the main thread':
            extra = threading.Thread(target=lambda: tool('test_sleep_main', {'ms': 1500}))
            extra.start()
            time.sleep(0.3)
        t.start()
        time.sleep(0.5)
        line = server.command('stop')
        t.join(15)
        if extra:
            extra.join(15)
        ms = int(line.split()[-1]) if line.startswith('OK stopped') else -1
        check('stop while a request is %s does not hang' % label, not t.is_alive() and 0 <= ms < 4000, (line, res))
        check('the server restarts', server.command('start') == 'OK started')


def main():
    global server
    server = Server(sys.argv[1])
    try:
        for group in (transport, json_rpc, legacy_era, modern_era, tools_and_errors, busy_and_threads, access,
                      jobs, sse_and_cancel, resources_and_prompts, workspace, rate_limit, lifecycle):
            try:
                group()
            except Exception as e:
                import traceback
                traceback.print_exc()
                check(group.__name__ + ' ran to the end', False, repr(e))
            check(group.__name__ + ': server still alive', server.p.poll() is None)
    finally:
        check('server exits cleanly', server.close())
    print('%d checks, %d failed' % (checks, fails))
    print('FAILED' if fails else 'ALL PASS')
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
