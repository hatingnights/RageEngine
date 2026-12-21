"""Second phase: permissions granted through the MCP Manager UI (analyze + write_workspace)."""
import json, os, sys, urllib.request, urllib.error
URL = 'http://127.0.0.1:18337/mcp'
TOK = os.environ['RAGE_TEST_TOKEN']
fails = 0

def rpc(method, params=None, rid=1):
    req = urllib.request.Request(URL, data=json.dumps({'jsonrpc': '2.0', 'id': rid, 'method': method, 'params': params or {}}).encode(),
                                 headers={'Authorization': 'Bearer ' + TOK, 'Content-Type': 'application/json'}, method='POST')
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read().decode())

def call(name, args=None):
    return rpc('tools/call', {'name': name, 'arguments': args or {}})

def check(name, cond, extra=''):
    global fails
    print(('ok   ' if cond else 'FAIL ') + name + (' ' + str(extra)[:300] if not cond else ''))
    if not cond: fails += 1

names = [t['name'] for t in rpc('tools/list')['result']['tools']]
check('granted tools now listed', 'add_bookmark' in names and 'analyze_pe_file' in names and 'compare_snapshots' in names, names)
r = call('add_bookmark', {'name': 'hp', 'address': '0x7FF612340000', 'note': 'ai guess'})
check('bookmark created, unverified', r['result']['structuredContent']['provenance'] == 'unverified', r)
r = call('add_bookmark', {'name': 'bad', 'address': 'zzzz'})
check('bad address rejected', r['result'].get('isError') is True, r)
r = call('list_bookmarks')
sc = r['result']['structuredContent']
check('bookmark listed with provenance', sc['total'] == 1 and sc['items'][0]['provenance'] == 'unverified', sc)
a = call('save_snapshot', {'name': 'a', 'hex': '00112233445566778899'})['result']['structuredContent']['id']
b = call('save_snapshot', {'name': 'b', 'hex': '00112299445566778800'})['result']['structuredContent']['id']
r = call('compare_snapshots', {'a': a, 'b': b})['result']['structuredContent']
check('snapshot diff runs', r['changed_bytes'] == 2 and r['run_count'] == 2, r)
r = call('get_snapshot_metadata', {'id': a})['result']['structuredContent']
check('snapshot integrity ok', r['integrity'] is True, r)
r = call('compare_snapshots', {'a': a, 'b': 999})
check('missing snapshot is an error result', r['result'].get('isError') is True, r)
r = call('inspect_buffer', {'hex': '00112233', 'endianness': 'big'})['result']['structuredContent']
check('inspect_buffer big endian', r['first4']['uint32'] == 0x00112233, r)
r = call('inspect_buffer', {'hex': 'zz'})
check('inspect_buffer bad hex', r['result'].get('isError') is True, r)
r = call('inspect_buffer', {'hex': '00', 'endianness': 'middle'})
check('enum violation rejected', 'error' in r and r['error']['code'] == -32602, r)
r = call('analyze_pe_file', {'path': os.path.join(os.environ['SystemRoot'], 'System32', 'notepad.exe')})['result']['structuredContent']
check('PE analysis of notepad.exe', r.get('valid') is True or r.get('Valid') is True or 'sections' in r, list(r)[:8])
r = call('analyze_pe_file', {'path': os.path.join(os.environ['SystemRoot'], 'win.ini')})
check('non-PE file reported as error', r['result'].get('isError') is True, r)
r = call('analyze_pe_file', {'path': '..\\..\\x.exe'})
check('path traversal rejected', r['result'].get('isError') is True, r)
r = call('export_analysis')['result']['structuredContent']
check('export_analysis document', r['format'] == 'rageengine-analysis' and len(r['snapshots']['snapshots']) == 2, r)
hist = call('get_tool_history', {'limit': 100})['result']['structuredContent']['items']
check('audit has ok + error entries', {'ok', 'error'} <= {i['status'] for i in hist})
check('token absent from history', TOK not in json.dumps(hist))
print('FAILED' if fails else 'ALL PASS')
sys.exit(1 if fails else 0)
