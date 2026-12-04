#!/usr/bin/env python3
"""iPad 앱의 통신 로직(RemoteConnection.swift, MessageConnection.swift, PadDeskAuth)을 그대로 옮긴 시험 클라이언트.

Swift 코드를 읽고 독립적으로 작성했으므로, 호스트(Rust)와 양쪽 해석이 어긋나면 여기서 드러난다.
CryptoKit의 HKDF/HMAC/ChaChaPoly는 표준 구현이라 cryptography 라이브러리와 결과가 같다.
"""
import hashlib
import hmac as hmaclib
import json
import os
import socket
import struct

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

HELLO, RESIZE, KEY, TEXT, POINTER_MOVE, POINTER_BUTTON, SCROLL, FRAME_ACK, REQUEST_KEYFRAME, PING, \
    INPUT_SOURCE_TOGGLE, RELEASE_ALL_KEYS, STREAM_SETTINGS = range(1, 14)
CLIPBOARD = 40
HELLO_ACK, DISPLAY_INFO, VIDEO_FRAME, CURSOR_IMAGE, CURSOR_POSITION, PONG, SESSION_ERROR, AUDIO = range(64, 72)
AUTH_CHALLENGE, AUTH_RESPONSE, AUTH_RESULT = 100, 101, 102
AUTH_TYPES = {AUTH_CHALLENGE, AUTH_RESPONSE, AUTH_RESULT}


def hkdf(ikm, salt, info):
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=info).derive(ikm)


def auth_key(password):
    secret = password.encode() if password else b"paddesk"
    return hkdf(secret, b"PadDesk-auth-salt-v2", b"auth")


def nonce(counter):
    return b"\0" * 4 + struct.pack(">Q", counter)


def default_settings(**kw):
    s = dict(displayMode="mainDisplay", desktopScale=2.0, codec="h264", maxBitrateMbps=30, frameRate=60,
             resolutionScale=1.0, localCursor=True, audioEnabled=True)
    s.update(kw)
    return s


class Client:
    def __init__(self, host, port, password, timeout=10):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.password = password
        self.send_cipher = None
        self.recv_cipher = None
        self.send_counter = 0
        self.recv_counter = 0
        self.keys = None

    def close(self):
        self.sock.close()

    def _read(self, n):
        buf = bytearray()
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise EOFError("연결이 닫혔습니다")
            buf += chunk
        return bytes(buf)

    def recv(self):
        length, t = struct.unpack(">IB", self._read(5))
        payload = self._read(length) if length else b""
        if self.recv_cipher and t not in AUTH_TYPES:
            payload = self.recv_cipher.decrypt(nonce(self.recv_counter), payload, None)
            self.recv_counter += 1
        return t, payload

    def send(self, t, payload=b""):
        if self.send_cipher and t not in AUTH_TYPES:
            payload = self.send_cipher.encrypt(nonce(self.send_counter), payload, None)
            self.send_counter += 1
        self.sock.sendall(struct.pack(">IB", len(payload), t) + payload)

    def authenticate(self):
        t, server_nonce = self.recv()
        assert t == AUTH_CHALLENGE, t
        assert len(server_nonce) == 32
        client_nonce = os.urandom(32)
        base = auth_key(self.password)
        proof = hmaclib.new(base, server_nonce + client_nonce + b"client", hashlib.sha256).digest()
        self.send(AUTH_RESPONSE, struct.pack(">I", 32) + client_nonce + struct.pack(">I", 32) + proof)
        t, result = self.recv()
        assert t == AUTH_RESULT, t
        if result != b"\x01":
            return False
        salt = server_nonce + client_nonce
        self.send_cipher = ChaCha20Poly1305(hkdf(base, salt, b"c2s"))
        self.recv_cipher = ChaCha20Poly1305(hkdf(base, salt, b"s2c"))
        return True

    def hello(self, width=2360, height=1640, settings=None, version=2, name="시험 iPad"):
        self.send(HELLO, json.dumps(dict(protocolVersion=version, deviceName=name, pixelWidth=width,
                                         pixelHeight=height, screenScale=2,
                                         settings=settings or default_settings())).encode())

    def key(self, code, down):
        self.send(KEY, struct.pack(">HB", code, 1 if down else 0))

    def move(self, x, y):
        self.send(POINTER_MOVE, struct.pack(">ff", x, y))

    def button(self, b, down, x, y):
        self.send(POINTER_BUTTON, struct.pack(">BBff", b, 1 if down else 0, x, y))

    def scroll(self, dx, dy, phase=2, momentum=0):
        self.send(SCROLL, struct.pack(">ffBB", dx, dy, phase, momentum))

    def ack(self, frame_id):
        self.send(FRAME_ACK, struct.pack(">I", frame_id))

    def clipboard(self, text, paste=False):
        self.send(CLIPBOARD, bytes([1 if paste else 0]) + text.encode())


def parse_frame(p):
    frame_id, flags, codec, w, h, count = struct.unpack(">IBBHHB", p[:11])
    pos = 11
    sets = []
    for _ in range(count):
        n = struct.unpack(">H", p[pos:pos + 2])[0]
        sets.append(p[pos + 2:pos + 2 + n])
        pos += 2 + n
    return dict(id=frame_id, key=bool(flags & 1), codec=codec, w=w, h=h, sets=sets, data=p[pos:])


def avcc_nals(data):
    """AVCC가 정확히 끝까지 나뉘는지도 함께 검사한다 (iPad 디코더가 요구하는 조건)"""
    pos = 0
    out = []
    while pos < len(data):
        n = struct.unpack(">I", data[pos:pos + 4])[0]
        assert n > 0 and pos + 4 + n <= len(data), f"AVCC 길이가 어긋남 pos={pos} n={n} total={len(data)}"
        out.append(data[pos + 4:pos + 4 + n])
        pos += 4 + n
    return out


class Decoder:
    """iPad의 VideoStreamRenderer와 같은 입력(파라미터 세트 + AVCC)으로 실제 디코드해 본다"""

    def __init__(self, codec="h264"):
        import av
        self.ctx = av.CodecContext.create(codec, "r")
        self.sets = None
        self.decoded = 0
        self.last = None

    def feed(self, f):
        import av
        if f["key"] and f["sets"]:
            self.sets = f["sets"]
        assert self.sets, "키프레임 전에 파라미터 세트가 없습니다"
        annexb = b""
        if f["key"]:
            for s in self.sets:
                annexb += b"\0\0\0\1" + s
        for nal in avcc_nals(f["data"]):
            annexb += b"\0\0\0\1" + nal
        for frame in self.ctx.decode(av.Packet(annexb)):
            self.decoded += 1
            self.last = frame
