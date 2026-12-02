#!/usr/bin/env python3
"""Exercise the production Swift V3 provider over loopback HTTP + WebSocket.

No Apple calls, real accounts, private ADI blobs, or external test services.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

IDENTIFIER = bytes(range(16))
BLOB = b'fixture-adi-pb'
COUNTS = {'requests': 0, 'legacy': 0, 'headers': 0, 'provisions': 0}
LOCK = threading.Lock()

def encoded(value):
    return base64.b64encode(value).decode('ascii')

def decoded(value):
    try:
        return base64.b64decode(value, validate=True)
    except (TypeError, ValueError):
        return None

class Fixture(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        pass

    def reply(self, value):
        body = json.dumps(value).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        length = int(self.headers.get('Content-Length', '0'))
        if self.path != '/v3/get_headers' or not 0 < length <= 4096:
            self.send_error(400)
            return
        body = json.loads(self.rfile.read(length))
        with LOCK:
            COUNTS['requests'] += 1
            COUNTS['headers'] += 1
        if decoded(body.get('identifier')) != IDENTIFIER:
            self.reply({'result': 'GetHeadersError', 'message': 'fixture identifier must be Base64 of the original 16 bytes'})
        elif decoded(body.get('adi_pb')) != BLOB:
            self.reply({'result': 'GetHeadersError', 'message': 'fixture ADI blob refused'})
        else:
            self.reply({'result': 'Headers', 'X-Apple-I-MD': encoded(b'fixture-otp'),
                        'X-Apple-I-MD-M': encoded(b'fixture-machine'), 'X-Apple-I-MD-RINFO': '17106176'})

    def frame(self, value):
        body = json.dumps(value).encode()
        prefix = bytes([0x81, len(body)]) if len(body) < 126 else b'\x81\x7e' + struct.pack('!H', len(body))
        self.wfile.write(prefix + body)
        self.wfile.flush()

    def message(self):
        header = self.rfile.read(2)
        if len(header) != 2 or header[0] & 15 != 1:
            raise ValueError('expected fixture text frame')
        length = header[1] & 127
        if length == 126:
            length = struct.unpack('!H', self.rfile.read(2))[0]
        if length > 4096 or not header[1] & 128:
            raise ValueError('invalid fixture frame')
        mask = self.rfile.read(4)
        body = self.rfile.read(length)
        return json.loads(bytes(v ^ mask[i % 4] for i, v in enumerate(body)))

    def do_GET(self):
        if self.path == '/_fixture/stats':
            with LOCK:
                result = dict(COUNTS)
            self.reply(result)
            return
        if self.path != '/v3/provisioning_session':
            with LOCK:
                COUNTS['legacy'] += 1
            self.reply({'result': 'GetHeadersError', 'message': 'legacy fixture use forbidden'})
            return
        with LOCK:
            COUNTS['requests'] += 1
            COUNTS['provisions'] += 1
        key = self.headers['Sec-WebSocket-Key']
        accept = encoded(hashlib.sha1((key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest())
        self.send_response(101)
        self.send_header('Upgrade', 'websocket')
        self.send_header('Connection', 'Upgrade')
        self.send_header('Sec-WebSocket-Accept', accept)
        self.end_headers()
        self.connection.settimeout(15)
        self.close_connection = True
        self.frame({'result': 'GiveIdentifier'})
        if decoded(self.message().get('identifier')) != IDENTIFIER:
            self.frame({'result': 'InvalidIdentifier'})
            return
        self.frame({'result': 'GiveStartProvisioningData'})
        if decoded(self.message().get('spim')) != b'fixture-spim':
            self.frame({'result': 'InvalidSPIM'})
            return
        self.frame({'result': 'GiveEndProvisioningData', 'cpim': encoded(b'fixture-cpim')})
        finish = self.message()
        if decoded(finish.get('ptm')) != b'fixture-ptm' or decoded(finish.get('tk')) != b'fixture-tk':
            self.frame({'result': 'InvalidFinish'})
            return
        self.frame({'result': 'ProvisioningSuccess', 'adi_pb': encoded(BLOB)})

def main():
    root = Path(__file__).resolve().parents[1]
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(os.environ, SIDESIGN_WIRE_FIXTURE=f'http://127.0.0.1:{server.server_port}')
    args = sys.argv[1:]
    try:
        return subprocess.call(['swift', 'test', '--disable-automatic-resolution', *args], cwd=root, env=env)
    finally:
        server.shutdown()
        server.server_close()

if __name__ == '__main__':
    raise SystemExit(main())
