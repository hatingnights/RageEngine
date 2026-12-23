"""Live checks of a freshly started server, before any grant: both protocol eras and the refusals.
Usage: python -I runtime_mcp_check.py <mcp-session.json>"""
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mcp_live import Server, VERSION, check, finish  # noqa: E402

server = Server(sys.argv[1])

status, _ = server.raw('{"jsonrpc":"2.0","id":1,"method":"ping"}', token=False)
check('no token: 401', status == 401, status)
status, _ = server.raw('{"jsonrpc":"2.0","id":1,"method":"ping"}', {'Authorization': 'Bearer wrong'}, token=False)
check('wrong token: 401', status == 401, status)
status, _ = server.raw('{"jsonrpc":"2.0","id":1,"method":"ping"}', {'Origin': 'http://evil.example'})
check('browser origin: 403', status == 403, status)
status, _ = server.raw(None, method='GET')
check('GET: 405', status == 405, status)

status, data = server.raw(json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {
    'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 't', 'version': '1'}}}))
init = json.loads(data).get('result', {})
check('legacy initialize 2025-06-18', status == 200 and init.get('protocolVersion') == '2025-06-18', data)

discover = server.rpc('server/discover')
check('server/discover lists the current version', VERSION in discover['result']['supportedVersions'], discover)

tools = server.rpc('tools/list')['result']['tools']
names = [t['name'] for t in tools]
check('every tool is listed before any grant', len(names) >= 69 and
      {'get_status', 'request_access', 'read_memory', 'patch_code', 'execute_lua'} <= set(names), len(names))
print('     %d tools' % len(names))
check('resources listed', len(server.rpc('resources/list')['result']['resources']) >= 4)
check('prompts listed', len(server.rpc('prompts/list')['result']['prompts']) >= 4)

state = server.ok('get_status answers', 'get_status')
check('no access by default', state.get('access', {}).get('state') == 'none', state.get('access'))
check('engine part of the status', 'process_open_in_window' in state.get('engine', {}), state.get('engine'))
server.refused('reading memory without a grant', 'read_memory', {'address': '0x10000'}, 'no_access')
server.refused('Lua without a grant', 'execute_lua', {'code': 'return 1'}, 'no_access')
server.refused('PE analysis needs the analyze level', 'inspect_buffer', {'hex': '00'}, 'tier_required')
server.refused('a protected process is never granted', 'request_access',
               {'pid': 4, 'levels': ['inspect'], 'reason': 'test'}, 'no_access')

lua = server.ok('lua_api_search finds documentation', 'lua_api_search', {'query': 'readInteger'})
check('with matches', lua.get('total_matches', 0) > 0, lua)

# the bridge against the real server, the token coming from the session file
bridge = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'RageEngine', 'bin',
                      'rageengine-mcp-bridge.py')
env = {k: v for k, v in os.environ.items() if k != 'RAGEENGINE_MCP_TOKEN'}
lines = [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {
    'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 't', 'version': '1'}}},
    {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
    {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': 'get_status', 'arguments': {}}}]
done = subprocess.run([sys.executable, bridge, '--session-file', sys.argv[1]],
                      input=''.join(json.dumps(x) + '\n' for x in lines).encode(), capture_output=True,
                      env=env, timeout=30)
replies = {r['id']: r for r in (json.loads(x) for x in done.stdout.decode('utf-8').split('\n') if x)}
check('bridge: initialize through the real server', 'result' in replies.get(1, {}), done.stderr)
check('bridge: a tool call', replies.get(2, {}).get('result', {}).get('structuredContent', {})
      .get('server', {}).get('port') == server.port, replies.get(2))
finish()
