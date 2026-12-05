import importlib.util
import pathlib
import unittest
import http.client
import http.server
import threading

spec = importlib.util.spec_from_file_location('gateway', pathlib.Path(__file__).resolve().parents[1] / 'pawcare_public_gateway.py')
gateway = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gateway)

class PublicApiPaths(unittest.TestCase):
    def test_customer_provider_and_authenticated_webhook_paths_allowed(self):
        for path in ['/api/v1/auth/me', '/api/v1/provider/services', '/api/v1/media/provider-covers/a.png', '/api/v1/payments/webhook']:
            self.assertTrue(gateway.public_api_path(path), path)
    def test_internal_and_admin_cannot_be_reached_by_encoded_or_mixed_paths(self):
        for path in ['/api/v1/admin', '/api/v1/Admin/users', '/api/v1/internal/ai/scoring-events', '/api/v1/%61dmin/users', '/api/v1/%2e%2e/admin', '/api/v1/%252e%252e/admin', '/api/v1//admin', '/api/v1/admin;foo/users', '/api/v1/%3badmin', '/api/payments/webhook', 'http://evil.example/api/v1/auth/me']:
            self.assertFalse(gateway.public_api_path(path), path)

class _Backend(http.server.BaseHTTPRequestHandler):
    count = 0
    def do_GET(self):
        type(self).count += 1
        self.send_response(401 if self.path == '/api/v1/auth/me' else 200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', '2')
        self.end_headers()
        self.wfile.write(b'{}')
    def log_message(self, *args): pass

class GatewayIntegration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.backend = http.server.ThreadingHTTPServer(('127.0.0.1', 0), _Backend)
        cls.front = http.server.ThreadingHTTPServer(('127.0.0.1', 0), gateway.Gateway)
        cls.front.mode = 'api'
        cls.front.upstream_port = cls.backend.server_port
        for server in (cls.backend, cls.front):
            threading.Thread(target=server.serve_forever, daemon=True).start()
    @classmethod
    def tearDownClass(cls):
        for server in (cls.backend, cls.front):
            server.shutdown(); server.server_close()
    def fetch(self, path):
        conn = http.client.HTTPConnection('127.0.0.1', self.front.server_port, timeout=3)
        conn.request('GET', path)
        response = conn.getresponse(); status = response.status; response.read(); conn.close()
        return status
    def test_filters_internal_and_preserves_backend_auth(self):
        before = _Backend.count
        self.assertEqual(404, self.fetch('/api/v1/internal/ai/scoring-events'))
        self.assertEqual(404, self.fetch('/api/v1/admin/withdrawals'))
        self.assertEqual(before, _Backend.count)
        self.assertEqual(401, self.fetch('/api/v1/auth/me'))
        self.assertEqual(200, self.fetch('/api/v1/health'))

if __name__ == '__main__': unittest.main()
