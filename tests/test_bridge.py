import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# The same tests for both bridges: RAGE_BRIDGE names the native one (rageengine-mcp-bridge.exe).
BRIDGE = Path(os.environ.get('RAGE_BRIDGE') or
              Path(__file__).resolve().parents[1] / 'RageEngine/bin/rageengine-mcp-bridge.py')
COMMAND = [sys.executable, str(BRIDGE)] if BRIDGE.suffix == '.py' else [str(BRIDGE)]
VERSION = 'io.modelcontextprotocol/protocolVersion'


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body, kind='application/json'):
        data = json.dumps(body, ensure_ascii=False).encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', kind)
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if self.headers.get('Authorization') != 'Bearer ' + self.server.token:
            self.send_response(401)
            self.end_headers()
            return
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        method = request.get('method')
        self.server.seen.append((method, dict(self.headers), request))
        if 'id' not in request:
            self.send_response(202)
            self.end_headers()
            return
        result = {}
        if method == 'initialize':
            result = {'protocolVersion': '2025-06-18'}
        if method == 'unicode':
            result = {'text': '\u00e8 \u6f22 \U0001F600', 'echo': request['params']['text']}
        if method == 'large':
            result = {'text': 'x' * (3 * 1024 * 1024)}
        if method == 'escapes':
            result = {'text': 'line\n' * 200000}
        if method == 'chunked':
            data = json.dumps({'jsonrpc': '2.0', 'id': request['id'], 'result': {'chunks': True}}).encode('utf-8')
            self.wfile.write(b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
                             b'Transfer-Encoding: chunked\r\n\r\n')
            for start in range(0, len(data), 7):
                piece = data[start:start + 7]
                self.wfile.write(b'%x\r\n%s\r\n' % (len(piece), piece))
            self.wfile.write(b'0\r\n\r\n')
            return
        if method == 'refused':
            self.reply(400, {'jsonrpc': '2.0', 'id': None,
                             'error': {'code': -32020, 'message': 'Header mismatch'}})
            return
        if method == 'stream':
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            for message in ({'jsonrpc': '2.0', 'method': 'notifications/progress',
                             'params': {'progressToken': 'p', 'progress': 1}},
                            {'jsonrpc': '2.0', 'id': request['id'], 'result': {'done': True}}):
                self.wfile.write(b': keep-alive\r\nevent: message\r\ndata: '
                                 + json.dumps(message).encode('utf-8') + b'\r\n\r\n')
                self.wfile.flush()
            return
        if method == 'slow':
            # a stream that never ends by itself: notices when the client closes it
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            try:
                for _ in range(100):
                    self.wfile.write(b': waiting\r\n\r\n')
                    self.wfile.flush()
                    time.sleep(0.05)
            except OSError:
                self.server.aborted.set()
            return
        self.reply(200, {'jsonrpc': '2.0', 'id': request['id'], 'result': result})

    def log_message(self, *args):
        pass


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.server = Server(('127.0.0.1', 0), Handler)
        self.server.token = 'fixture'
        self.server.seen = []
        self.server.aborted = threading.Event()
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f'http://127.0.0.1:{self.server.server_port}/mcp'
        self.temp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def environment(self, token):
        # MCP stdio is UTF-8 whatever the console or the locale say, so talk bytes and
        # do not let the environment switch Python to UTF-8 for the bridge
        env = dict(os.environ, LOCALAPPDATA=self.temp.name)
        env.pop('PYTHONUTF8', None)
        env.pop('PYTHONIOENCODING', None)
        env.pop('RAGEENGINE_MCP_TOKEN', None)
        if token:
            env['RAGEENGINE_MCP_TOKEN'] = token
        return env

    def run_bridge(self, text, token='fixture', arguments=None):
        if arguments is None:
            arguments = ['--url', self.url]
        result = subprocess.run(COMMAND + arguments, input=text.encode('utf-8'),
                                capture_output=True, env=self.environment(token), timeout=30)
        result.stdout = result.stdout.decode('utf-8')
        result.replies = [json.loads(line) for line in result.stdout.split('\n') if line]
        return result

    def session(self, token, url=None):
        folder = Path(self.temp.name) / 'RageEngine'
        folder.mkdir(exist_ok=True)
        (folder / 'mcp-session.json').write_text(json.dumps({'url': url or self.url, 'token': token}))

    def test_request_and_notification(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
                                 '{"jsonrpc":"2.0","method":"ping","id":7}\n')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.replies, [{'jsonrpc': '2.0', 'id': 7, 'result': {}}])

    def test_non_ascii_text_both_ways(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"unicode","id":9,"params":{"text":"citt\u00e0 \u6f22"}}\n')
        self.assertEqual(result.replies[0].get('result'),
                         {'text': '\u00e8 \u6f22 \U0001F600', 'echo': 'citt\u00e0 \u6f22'})
        self.assertNotIn('\r', result.stdout)

    def test_large_export_passes(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"large","id":10}\n')
        self.assertEqual(len(result.replies[0]['result']['text']), 3 * 1024 * 1024)

    def test_modern_headers_come_from_the_body(self):
        meta = {VERSION: '2026-07-28'}
        lines = [{'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'_meta': meta, 'name': 'get_status'}},
                 {'jsonrpc': '2.0', 'id': 2, 'method': 'resources/read',
                  'params': {'_meta': meta, 'uri': 'rageengine://citt\u00e0'}}]
        self.run_bridge(''.join(json.dumps(x) + '\n' for x in lines))
        headers = {request['id']: headers for _, headers, request in self.server.seen}
        self.assertEqual(headers[1]['MCP-Protocol-Version'], '2026-07-28')
        self.assertEqual(headers[1]['Mcp-Method'], 'tools/call')
        self.assertEqual(headers[1]['Mcp-Name'], 'get_status')
        encoded = headers[2]['Mcp-Name']
        self.assertTrue(encoded.startswith('=?base64?') and encoded.endswith('?='), encoded)
        self.assertEqual(base64.b64decode(encoded[9:-2]).decode('utf-8'), 'rageengine://citt\u00e0')
        self.assertIn('text/event-stream', headers[1]['Accept'])

    def test_legacy_version_header_after_initialize(self):
        self.run_bridge('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n'
                        '{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
                        '{"jsonrpc":"2.0","id":2,"method":"ping"}\n')
        headers = {method: headers for method, headers, _ in self.server.seen}
        self.assertNotIn('MCP-Protocol-Version', headers['initialize'])
        self.assertEqual(headers['notifications/initialized']['MCP-Protocol-Version'], '2025-06-18')
        self.assertEqual(headers['ping']['MCP-Protocol-Version'], '2025-06-18')
        self.assertNotIn('Mcp-Method', headers['ping'])

    def test_event_stream_passes_progress_and_result(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"stream","id":3}\n')
        self.assertEqual([r.get('method') for r in result.replies], ['notifications/progress', None])
        self.assertEqual(result.replies[1], {'jsonrpc': '2.0', 'id': 3, 'result': {'done': True}})

    def test_error_body_of_a_refusal_is_forwarded(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"refused","id":4}\n')
        self.assertEqual(result.replies[0]['id'], 4)
        self.assertEqual(result.replies[0]['error']['code'], -32020)

    def test_requests_run_in_parallel_and_cancel_closes_the_stream(self):
        process = subprocess.Popen(COMMAND + ['--url', self.url], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=self.environment('fixture'))
        try:
            meta = {VERSION: '2026-07-28'}
            for message in ({'jsonrpc': '2.0', 'id': 'a', 'method': 'slow', 'params': {'_meta': meta}},
                            {'jsonrpc': '2.0', 'id': 'b', 'method': 'ping'}):
                process.stdin.write((json.dumps(message) + '\n').encode('utf-8'))
                process.stdin.flush()
            started = time.monotonic()
            self.assertEqual(json.loads(process.stdout.readline())['id'], 'b')
            self.assertLess(time.monotonic() - started, 4)
            process.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"a"}}\n')
            process.stdin.flush()
            self.assertTrue(self.server.aborted.wait(4), 'the server did not see the connection close')
            out, _ = process.communicate(timeout=10)
            self.assertEqual(out, b'')     # nothing is said about the cancelled request
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()

    def test_token_from_the_session_file(self):
        self.session('fixture')
        result = self.run_bridge('{"jsonrpc":"2.0","method":"ping","id":5}\n', token=None, arguments=[])
        self.assertEqual(result.replies, [{'jsonrpc': '2.0', 'id': 5, 'result': {}}])

    def test_session_file_pointing_elsewhere_is_refused(self):
        self.session('fixture', 'http://example.com:80/mcp')
        result = self.run_bridge('{"jsonrpc":"2.0","method":"ping","id":5}\n', token=None, arguments=[])
        self.assertEqual(result.replies[0]['error']['code'], -32000)

    def test_without_server_or_token_says_so(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"ping","id":5}\n', token=None, arguments=[])
        self.assertIn('not running', result.replies[0]['error']['message'])

    def test_health(self):
        result = self.run_bridge('', arguments=['--url', self.url, '--health'])
        self.assertEqual(result.returncode, 0, result.stderr)
        method, headers, _ = self.server.seen[-1]
        self.assertEqual((method, headers['Mcp-Method']), ('server/discover', 'server/discover'))

    def test_invalid_json(self):
        result = self.run_bridge('{\n')
        self.assertEqual(result.replies[0]['error']['code'], -32700)

    def test_auth_failure(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"ping","id":8}\n', token='wrong')
        self.assertEqual(result.replies[0]['error']['code'], -32000)

    def test_session_file_in_a_folder_with_accents(self):
        folder = Path(self.temp.name) / 'citt\u00e0 \u6f22'
        (folder / 'RageEngine').mkdir(parents=True)
        (folder / 'RageEngine' / 'mcp-session.json').write_text(
            json.dumps({'url': self.url, 'token': 'fixture'}), encoding='utf-8-sig')
        env = dict(self.environment(None), LOCALAPPDATA=str(folder))
        result = subprocess.run(COMMAND, input=b'{"jsonrpc":"2.0","method":"ping","id":5}\n',
                                capture_output=True, env=env, timeout=30)
        self.assertEqual(json.loads(result.stdout), {'jsonrpc': '2.0', 'id': 5, 'result': {}})

    def test_ids_come_back_as_sent(self):
        lines = ['{"jsonrpc":"2.0","method":"ping","id":12345678901234567890}',
                 '{"jsonrpc":"2.0","method":"ping","id":"a \\u00e8 b"}']
        result = self.run_bridge('\n'.join(lines) + '\n')
        self.assertEqual(sorted(str(r['id']) for r in result.replies), ['12345678901234567890', 'a \u00e8 b'])

    def test_chunked_answer(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"chunked","id":11}\n')
        self.assertEqual(result.replies, [{'jsonrpc': '2.0', 'id': 11, 'result': {'chunks': True}}])

    def test_answer_full_of_escapes_passes_quickly(self):
        started = time.monotonic()
        result = self.run_bridge('{"jsonrpc":"2.0","method":"escapes","id":12}\n')
        self.assertEqual(result.replies[0]['result']['text'], 'line\n' * 200000)
        self.assertLess(time.monotonic() - started, 20)

    def test_bad_messages_do_not_stop_it(self):
        lines = [b'[' * 100000, b'{"jsonrpc":"2.0","method":"\xff","id":1}', b'x' * (1024 * 1024 + 10),
                 b'[1,2]', b'{"jsonrpc":"2.0","method":"ping","id":2}']
        result = subprocess.run(COMMAND + ['--url', self.url], input=b'\n'.join(lines) + b'\n',
                                capture_output=True, env=self.environment('fixture'), timeout=30)
        replies = [json.loads(line) for line in result.stdout.split(b'\n') if line]
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([r.get('error', {}).get('code') for r in replies], [-32700, -32700, -32700, -32600, None])
        self.assertEqual(replies[-1]['id'], 2)

    def test_a_wrong_timeout_is_a_usage_error(self):
        result = self.run_bridge('', arguments=['--url', self.url, '--timeout', '0'])
        self.assertEqual((result.returncode, result.stdout), (2, ''))

    def test_non_loopback_endpoint_rejected(self):
        result = self.run_bridge('', arguments=['--url', 'http://example.com/mcp'])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
