#!/usr/bin/env python3
"""가짜 캡처를 쓰는 리눅스 호스트에 iPad와 같은 방식으로 접속해 세션 전체를 시험한다."""
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(__file__))
from ipad_client import *  # noqa

BIN, VIDEO = sys.argv[1], sys.argv[2]
PORT = 50505
PASSWORD = "3333"

events = []
proc = subprocess.Popen([BIN, VIDEO, PASSWORD], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)


def pump():
    for line in proc.stdout:
        events.append(line.strip())


threading.Thread(target=pump, daemon=True).start()
for _ in range(100):
    if any(e.startswith("EVENT listening") for e in events):
        break
    time.sleep(0.05)
PORT = int(next(e for e in events if e.startswith("EVENT listening")).split()[-1])

passed = failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print(f"  통과  {name}")
    else:
        failed += 1
        print(f"  실패  {name} {detail}")


def wait_event(prefix, timeout=3.0):
    end = time.time() + timeout
    while time.time() < end:
        for e in events:
            if e.startswith(prefix):
                return e
        time.sleep(0.02)
    return None


def clear_events():
    events.clear()


def read_until(c, t_wanted, timeout=5.0, on_other=None):
    c.sock.settimeout(timeout)
    end = time.time() + timeout
    while time.time() < end:
        t, p = c.recv()
        if t == t_wanted:
            return p
        if on_other:
            on_other(t, p)
    raise TimeoutError(t_wanted)


print("[인증]")
c = Client("127.0.0.1", PORT, "9999")
check("틀린 비밀번호는 거부", c.authenticate() is False)
try:
    c.sock.settimeout(3)
    c.recv()
    check("거부 후 연결이 닫힘", False)
except (EOFError, ConnectionError):
    check("거부 후 연결이 닫힘", True)
c.close()

# 인증 없이 입력을 보내도 무시되어야 한다
c = Client("127.0.0.1", PORT, PASSWORD)
t, _ = c.recv()
clear_events()
c.send(KEY, struct.pack(">HB", 0, 1))
c.send(HELLO, b"{}")
time.sleep(0.3)
check("인증 전 입력은 무시", wait_event("EVENT key", 0.2) is None)
c.close()

# 인증 전에 큰 메시지로 메모리를 잡아먹을 수 없어야 한다
c = Client("127.0.0.1", PORT, PASSWORD)
c.recv()
c.sock.sendall(struct.pack(">IB", 30_000_000, HELLO))
try:
    c.sock.settimeout(3)
    c.recv()
    check("인증 전 큰 메시지는 끊음", False)
except (EOFError, ConnectionError):
    check("인증 전 큰 메시지는 끊음", True)
c.close()

print("[접속·영상]")
c = Client("127.0.0.1", PORT, PASSWORD)
check("맞는 비밀번호 통과", c.authenticate() is True)
c.hello(settings=default_settings(displayMode="dedicated"))
info = json.loads(read_until(c, HELLO_ACK))
check("helloAck 필드", info["protocolVersion"] == 2 and info["displayWidthPoints"] == 640
      and info["displayMode"] == "mainDisplay" and info["screenRecordingGranted"] is True, info)
check("지원하지 않는 모드 안내", bool(info.get("notice")), info)
check("한글 호스트 이름", info["hostName"] == "시험 호스트", info)

dec = Decoder()
frames = []
others = {}


def note(t, p):
    others.setdefault(t, []).append(p)


t0 = time.time()
while len(frames) < 60:
    f = parse_frame(read_until(c, VIDEO_FRAME, on_other=note))
    c.ack(f["id"])
    frames.append(f)
    dec.feed(f)
check("첫 프레임은 키프레임 + SPS/PPS", frames[0]["key"] and len(frames[0]["sets"]) == 2
      and frames[0]["sets"][0][0] & 0x1f == 7 and frames[0]["sets"][1][0] & 0x1f == 8)
check("프레임 번호가 1부터 연속", [f["id"] for f in frames] == list(range(1, 61)))
check("크기 필드", frames[0]["w"] == 640 and frames[0]["h"] == 360)
check("AVCC에 시작 코드·AUD가 남지 않음",
      all((n[0] & 0x1f) != 9 for f in frames for n in avcc_nals(f["data"])))
check("키프레임이 아닌 프레임엔 파라미터 세트 없음", all(not f["sets"] for f in frames if not f["key"]))
check(f"FFmpeg 디코더가 모두 디코드 ({dec.decoded}장)", dec.decoded >= 55, dec.decoded)
check("디코드 크기", dec.last is not None and dec.last.width == 640 and dec.last.height == 360)

print("[보조 채널]")
while len(others.get(CURSOR_IMAGE, [])) < 1 or len(others.get(CLIPBOARD, [])) < 1 or len(others.get(AUDIO, [])) < 1:
    f = parse_frame(read_until(c, VIDEO_FRAME, on_other=note))
    c.ack(f["id"])
cur = others[CURSOR_IMAGE][0]
hx, hy, w, h = struct.unpack(">ffff", cur[:16])
check("커서 이미지 PNG", cur[16:24] == b"\x89PNG\r\n\x1a\n" and (w, h) == (2.0, 2.0) and (hx, hy) == (1.0, 1.0))
pos = others.get(CURSOR_POSITION, [b""])[0]
check("커서 위치는 0~1로 정규화", len(pos) == 8 and struct.unpack(">ff", pos) == (0.5, 0.5))
rate, ch = struct.unpack(">IB", others[AUDIO][0][:5])
check("오디오 헤더", rate == 48000 and ch == 2 and len(others[AUDIO][0]) == 5 + 480 * 4)
clip = others[CLIPBOARD][0]
check("클립보드(호스트→iPad)", clip[0] == 0 and clip[1:].decode() == "호스트 클립보드")

t_ping = 123456789012
c.send(PING, struct.pack(">Q", t_ping))
pong = read_until(c, PONG, on_other=lambda t, p: c.ack(parse_frame(p)["id"]) if t == VIDEO_FRAME else None)
check("ping/pong", struct.unpack(">Q", pong)[0] == t_ping)

print("[입력]")
clear_events()
c.key(0x37, True)
c.key(0x08, True)
c.key(0x08, False)
c.key(0x37, False)
c.move(0.25, 0.75)
c.button(0, True, 0.25, 0.75)
c.button(0, False, 0.25, 0.75)
c.scroll(1.5, -2.5, 2, 0)
c.send(TEXT, "안녕".encode())
c.send(INPUT_SOURCE_TOGGLE)
c.clipboard("iPad에서 복사", paste=True)
ok = wait_event("EVENT paste")
check("⌘C가 Ctrl+C로 변환", any("code=8 down=true" in e and "scan: 29" in e and "scan: 46" in e for e in events), events[:4])
check("포인터 이동", "EVENT move 0.25 0.75" in events)
check("버튼", "EVENT button 0 true 0.25 0.75" in events and "EVENT button 0 false 0.25 0.75" in events)
check("스크롤", "EVENT scroll 1.5 -2.5 Changed None" in events)
check("유니코드 텍스트", 'EVENT text "안녕"' in events)
check("한/영 전환", "EVENT toggle" in events)
check("클립보드(iPad→호스트) + 붙여넣기", 'EVENT clipboard "iPad에서 복사"' in events and bool(ok))

print("[흐름 제어]")
# ACK를 멈추면 3프레임 이상 보내지 않아야 한다
drained = []


def drain_for(seconds, ack):
    c.sock.settimeout(0.05)
    end = time.time() + seconds
    while time.time() < end:
        try:
            t, p = c.recv()
        except (TimeoutError, socket.timeout):
            continue
        if t == VIDEO_FRAME:
            f = parse_frame(p)
            drained.append(f)
            if ack:
                c.ack(f["id"])


drain_for(0.3, ack=True)  # 진행 중인 ACK 정리
drained.clear()
drain_for(1.0, ack=False)
check(f"ACK가 없으면 최대 3프레임 ({len(drained)}장)", 1 <= len(drained) <= 3, len(drained))
last_id = drained[-1]["id"]
drained.clear()
c.ack(last_id)
drain_for(0.5, ack=True)
check(f"ACK를 재개하면 다시 전송 ({len(drained)}장)", len(drained) >= 5, len(drained))

drained.clear()
c.send(REQUEST_KEYFRAME)
drain_for(0.5, ack=True)
check("키프레임 요청에 응답", any(f["key"] and f["sets"] for f in drained))

print("[설정 변경]")
clear_events()
c.send(RESIZE, struct.pack(">IIf", 1640, 2360, 2.0))
p = read_until(c, DISPLAY_INFO, on_other=lambda t, p: c.ack(parse_frame(p)["id"]) if t == VIDEO_FRAME else None)
check("회전하면 displayInfo로 응답", json.loads(p)["displayWidthPoints"] == 640)
check("변경된 크기로 재구성", wait_event("EVENT configure mode=mainDisplay client=1640x2360") is not None
      or wait_event("EVENT configure mode=dedicated client=1640x2360") is not None, events[:3])
clear_events()
c.send(STREAM_SETTINGS, json.dumps(default_settings(maxBitrateMbps=10, frameRate=120)).encode())
p = read_until(c, DISPLAY_INFO, on_other=lambda t, p: c.ack(parse_frame(p)["id"]) if t == VIDEO_FRAME else None)
check("비트레이트 변경 전달", wait_event("EVENT bitrate 10000000") is not None, events[:4])
check("프레임레이트 변경 전달", wait_event("EVENT configure", 1) is not None and "fps=120" in wait_event("EVENT configure", 1))

print("[변조·재접속]")
# 암호문을 한 비트 바꾸면 끊어야 한다
c2 = Client("127.0.0.1", PORT, PASSWORD)
c2.authenticate()
c2.hello()
read_until(c2, HELLO_ACK, on_other=lambda t, p: c2.ack(parse_frame(p)["id"]) if t == VIDEO_FRAME else None)
# 새 연결이 인증되면 이전 연결은 끊긴다
try:
    c.sock.settimeout(3)
    while True:
        c.recv()
except (EOFError, ConnectionError):
    check("새 연결이 들어오면 이전 연결 종료", True)
except (TimeoutError, socket.timeout):
    check("새 연결이 들어오면 이전 연결 종료", False)
clear_events()
bad = c2.send_cipher.encrypt(nonce(c2.send_counter), struct.pack(">HB", 0, 1), None)
bad = bytes([bad[0] ^ 1]) + bad[1:]
c2.sock.sendall(struct.pack(">IB", len(bad), KEY) + bad)
try:
    c2.sock.settimeout(3)
    while True:
        c2.recv()
except (EOFError, ConnectionError):
    check("변조된 메시지를 받으면 연결 종료", True)
except (TimeoutError, socket.timeout):
    check("변조된 메시지를 받으면 연결 종료", False)
check("연결이 끊기면 키를 모두 뗌", wait_event("EVENT release_all", 3) is not None)
check("잠자기 방지 해제", wait_event("EVENT activity false", 3) is not None)
check("8초 뒤 해상도 복원 예약", wait_event("EVENT restore_display", 10) is not None)

c3 = Client("127.0.0.1", PORT, PASSWORD)
c3.authenticate()
c3.hello(version=1)
p = read_until(c3, SESSION_ERROR)
check("앱 버전이 다르면 안내", "버전" in p.decode())
c3.close()

proc.kill()
print(f"\n통과 {passed}, 실패 {failed}")
sys.exit(1 if failed else 0)
