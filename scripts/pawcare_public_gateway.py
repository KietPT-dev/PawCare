#!/usr/bin/env python3
"""Loopback-only demo gateway: static provider site or restricted public API."""
import argparse
import http.client
import http.server
import mimetypes
from pathlib import Path
import posixpath
import re
import urllib.parse

MAX_REQUEST = 10 * 1024 * 1024
HOP = {'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
       'te', 'trailer', 'transfer-encoding', 'upgrade', 'host'}


def public_api_path(raw):
    parsed = urllib.parse.urlsplit(raw)
    if parsed.scheme or parsed.netloc:
        return False
    path = parsed.path
    # Reject encoded slashes, backslashes and dot segments before decoding.
    if re.search(r'%(?:2f|5c|2e|25)', path, re.IGNORECASE) or '\\' in path or ';' in path:
        return False
    decoded = urllib.parse.unquote(path)
    if any(part in ('.', '..') for part in decoded.split('/')) or '//' in decoded or ';' in decoded or any(ord(c) < 32 or ord(c) == 127 for c in decoded):
        return False
    lower = decoded.lower()
    if not (lower == '/api/v1' or lower.startswith('/api/v1/')):
        return False
    return not (lower == '/api/v1/internal' or lower.startswith('/api/v1/internal/')
                or lower == '/api/v1/admin' or lower.startswith('/api/v1/admin/'))


class Gateway(http.server.BaseHTTPRequestHandler):
    server_version = 'PawCareGateway'
    sys_version = ''

    def log_message(self, fmt, *args):
        # Paths may contain sensitive IDs or query parameters; do not log them.
        pass

    def send_error(self, code, message=None, explain=None):
        self.send_response(code)
        self.send_header('Content-Length', '0')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()

    def do_GET(self): self.dispatch()
    def do_HEAD(self): self.dispatch()
    def do_POST(self): self.dispatch()
    def do_PUT(self): self.dispatch()
    def do_DELETE(self): self.dispatch()
    def do_PATCH(self): self.dispatch()
    def do_OPTIONS(self): self.dispatch()

    def dispatch(self):
        if self.server.mode == 'web':
            return self.static()
        if not public_api_path(self.path):
            return self.send_error(404)
        if self.headers.get('Transfer-Encoding'):
            return self.send_error(400)
        try:
            length = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            return self.send_error(400)
        if length < 0 or length > MAX_REQUEST:
            return self.send_error(413)
        payload = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        headers['Host'] = '127.0.0.1:8081'
        # Never trust client supplied forwarding information.
        for key in list(headers):
            if key.lower().startswith('x-forwarded-') or key.lower() in ('forwarded', 'cf-connecting-ip'):
                del headers[key]
        conn = http.client.HTTPConnection('127.0.0.1', getattr(self.server, 'upstream_port', 8081), timeout=30)
        try:
            conn.request(self.command, self.path, body=payload, headers=headers)
            response = conn.getresponse()
            self.send_response(response.status)
            for key, value in response.getheaders():
                if key.lower() not in HOP and key.lower() != 'cache-control':
                    self.send_header(key, value)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Connection', 'close')
            self.end_headers()
            if self.command != 'HEAD':
                while True:
                    chunk = response.read(65536)
                    if not chunk: break
                    self.wfile.write(chunk)
        except (OSError, http.client.HTTPException):
            if not self.wfile.closed:
                try: self.send_error(502)
                except OSError: pass
        finally:
            conn.close()
            self.close_connection = True

    def static(self):
        if self.command not in ('GET', 'HEAD'):
            return self.send_error(405)
        raw = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
        if '\\' in raw or any(p in ('.', '..') for p in raw.split('/')):
            return self.send_error(404)
        relative = posixpath.normpath(raw).lstrip('/')
        root = self.server.root
        target = (root / relative).resolve()
        if not target.is_relative_to(root):
            return self.send_error(404)
        if not target.is_file():
            # Only navigation routes fall back to the SPA; missing assets stay 404.
            if Path(relative).suffix:
                return self.send_error(404)
            target = root / 'index.html'
        try:
            data = target.read_bytes()
        except OSError:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', mimetypes.guess_type(str(target))[0] or 'application/octet-stream')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Cache-Control', 'no-cache' if target.name == 'index.html' else 'public, max-age=3600')
        self.end_headers()
        if self.command != 'HEAD': self.wfile.write(data)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--mode', choices=('web', 'api'), required=True)
    parser.add_argument('--port', type=int, required=True)
    parser.add_argument('--root', default='pawcare-provider-web/dist')
    args = parser.parse_args()
    server = http.server.ThreadingHTTPServer(('127.0.0.1', args.port), Gateway)
    server.mode = args.mode
    server.root = Path(args.root).resolve()
    print(f'PawCare {args.mode} gateway listening on 127.0.0.1:{args.port}', flush=True)
    server.serve_forever()

if __name__ == '__main__': main()
