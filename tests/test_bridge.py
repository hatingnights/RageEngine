import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

BRIDGE = Path(__file__).resolve().parents[1] / 'RageEngine/bin/rageengine-mcp-bridge.py'


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.headers.get('Authorization') != 'Bearer fixture':
            self.send_error(401)
            return
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if 'id' not in request:
            self.send_response(202)
            self.end_headers()
            return
        data = json.dumps({'jsonrpc': '2.0', 'id': request['id'], 'result': {}}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.server = HTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f'http://127.0.0.1:{self.server.server_port}/mcp'

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def run_bridge(self, text, token='fixture', url=None):
        env = dict(os.environ, RAGEENGINE_MCP_TOKEN=token)
        return subprocess.run([sys.executable, str(BRIDGE), '--url', url or self.url],
                              input=text, capture_output=True, text=True, env=env, timeout=5)

    def test_request_and_notification(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
                                 '{"jsonrpc":"2.0","method":"ping","id":7}\n')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout), {'jsonrpc': '2.0', 'id': 7, 'result': {}})

    def test_invalid_json(self):
        result = self.run_bridge('{\n')
        self.assertEqual(json.loads(result.stdout)['error']['code'], -32700)

    def test_auth_failure(self):
        result = self.run_bridge('{"jsonrpc":"2.0","method":"ping","id":8}\n', token='wrong')
        self.assertEqual(json.loads(result.stdout)['error']['code'], -32000)

    def test_non_loopback_endpoint_rejected(self):
        result = self.run_bridge('', url='http://example.com/mcp')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
