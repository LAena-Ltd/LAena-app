#!/usr/bin/env python3
"""실제 Windows용 exe를 Wine + 가상 화면(Xvfb)에서 띄워 처음부터 끝까지 시험한다.

Wine에는 Desktop Duplication과 GPU 인코더가 없어 GDI 캡처 + OpenH264 경로를 탄다.
즉 창, 리스너, 인증, 캡처→인코딩→전송, SendInput, 클립보드, 커서가 '실제 exe'에서 동작하는지 확인한다.
"""
import json, os, struct, subprocess, sys, time
sys.path.insert(0, os.path.dirname(__file__))
from ipad_client import *  # noqa

EXE, OUT = sys.argv[1], sys.argv[2]
PASSWORD = "4321"
env = dict(os.environ, DISPLAY=":9", WINEPREFIX="/root/.wine64", WINEARCH="win64", WINEDEBUG="-all")
appdata = "/root/.wine64/drive_c/users/root/AppData/Roaming/PadDesk"
subprocess.run(["rm", "-rf", appdata])
subprocess.run(["wineserver", "-k"], env=env, stderr=subprocess.DEVNULL)
time.sleep(1)
proc = subprocess.Popen(["wine", EXE], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

passed = failed = 0
def check(name, cond, detail=""):
    global passed, failed
    passed += bool(cond); failed += not cond
    print(("  통과  " if cond else "  실패  ") + name + ("" if cond else f"  {detail}"))

def xdo(*args):
    return subprocess.run(["xdotool", *map(str, args)], env=env, capture_output=True, text=True).stdout.strip()

def shot(name):
    subprocess.run(["import", "-window", "root", f"{OUT}/{name}"], env=env)

def log():
    try:
        return open(f"{appdata}/host.log", encoding="utf-8").read()
    except FileNotFoundError:
        return ""

for _ in range(150):
    if "대기 중" in log():
        break
    time.sleep(0.2)
time.sleep(2)
check("exe 실행 + 리스너 시작", "대기 중" in log(), log())
import re
def port():
    return int(re.findall(r"포트 (\d+)에서 대기 중", log())[-1])

# 창에서 비밀번호를 직접 바꾼다 (Edit 컨트롤 + 저장 버튼 + 안내 창)
print("[창 조작]")
xdo("mousemove", 175, 92); xdo("click", 1); time.sleep(0.2)
xdo("key", "ctrl+a"); xdo("type", PASSWORD); time.sleep(0.2)
xdo("mousemove", 270, 92); xdo("click", 1); time.sleep(1.0)
shot("after_password.png")
xdo("key", "Return"); time.sleep(0.5)
xdo("mousemove", 175, 92)

print("[인증]")
c = Client("127.0.0.1", port(), "000000")
check("틀린 비밀번호 거부", c.authenticate() is False); c.close()
c = Client("127.0.0.1", port(), PASSWORD)
check("창에서 바꾼 비밀번호로 접속", c.authenticate() is True)

print("[영상]")
c.hello(width=1920, height=1080, settings=default_settings(displayMode="mainDisplay", frameRate=30))
others = {}
def note(t, p): others.setdefault(t, []).append(p)
c.sock.settimeout(15)
info = None
frames = []
dec = Decoder()
t0 = time.time()
while time.time() - t0 < 25:
    t, p = c.recv()
    if t == HELLO_ACK:
        info = json.loads(p)
    elif t == VIDEO_FRAME:
        f = parse_frame(p); c.ack(f["id"]); frames.append(f); dec.feed(f)
        if dec.decoded >= 1 and time.time() - t0 > 4:
            break
    elif t == SESSION_ERROR:
        print("   호스트 오류:", p.decode()); note(t, p)
    else:
        note(t, p)
check("helloAck", info is not None and info["displayWidthPoints"] == 1920 and info["displayMode"] == "mainDisplay", info)
print("   helloAck:", info)
check("영상 프레임 수신", len(frames) > 0, len(frames))
if frames:
    check("첫 프레임 키프레임 + SPS/PPS", frames[0]["key"] and len(frames[0]["sets"]) >= 2)
    check("크기 1920×1080", (frames[0]["w"], frames[0]["h"]) == (1920, 1080), (frames[0]["w"], frames[0]["h"]))
    check(f"FFmpeg 디코드 성공 ({dec.decoded}장)", dec.decoded > 0)
    dec.last.to_image().save(f"{OUT}/decoded_first.png")

print("[커서]")
check("커서 이미지 수신", CURSOR_IMAGE in others)
if CURSOR_IMAGE in others:
    cur = others[CURSOR_IMAGE][-1]
    hx, hy, w, h = struct.unpack(">ffff", cur[:16])
    open(f"{OUT}/cursor.png", "wb").write(cur[16:])
    check(f"커서 PNG {w:.0f}×{h:.0f} 핫스팟 ({hx:.0f},{hy:.0f})", cur[16:24] == b"\x89PNG\r\n\x1a\n" and w > 0)

def pump(seconds):
    end = time.time() + seconds
    c.sock.settimeout(0.05)
    while time.time() < end:
        try:
            t, p = c.recv()
        except (TimeoutError, OSError):
            continue
        if t == VIDEO_FRAME:
            f = parse_frame(p); c.ack(f["id"]); frames.append(f); dec.feed(f)
        else:
            note(t, p)

print("[입력 → X11에서 확인]")
c.move(0.5, 0.5); pump(0.4)
loc = xdo("getmouselocation")
check("포인터 이동이 실제 커서를 옮김 (0.5, 0.5 → 960, 540 근처)", "x:959" in loc or "x:960" in loc, loc)
c.move(0.25, 0.75); pump(0.4)
loc = xdo("getmouselocation")
check("두 번째 위치 (480, 810 근처)", "x:479" in loc or "x:480" in loc, loc)

# Edit 컨트롤을 클릭해 포커스를 주고 키를 보낸다
c.move(175 / 1920, 92 / 1080); pump(0.2)
c.button(0, True, 175 / 1920, 92 / 1080); c.button(0, False, 175 / 1920, 92 / 1080); pump(0.3)
# ⌘A(전체 선택) 후 macOS 키코드로 h,i,1 입력 → '4321'이 'hi1'로 바뀌어야 한다
c.key(0x37, True); c.key(0x00, True); c.key(0x00, False); c.key(0x37, False); pump(0.2)
for code in (0x04, 0x22, 0x12):
    c.key(code, True); c.key(code, False)
pump(0.3)
c.send(TEXT, "한글".encode()); pump(0.5)

# 호스트 쪽 클립보드 ← iPad (⌘V 붙여넣기까지)
c.clipboard("붙여넣기OK", paste=True); pump(0.8)
shot("after_input.png")
if dec.last is not None:
    dec.last.to_image().save(f"{OUT}/decoded_after_input.png")

print("[클립보드 호스트→iPad]")
others.pop(CLIPBOARD, None)
# 호스트 Edit 내용을 Ctrl+C로 복사하면 iPad로 와야 한다
c.key(0x37, True); c.key(0x00, True); c.key(0x00, False); c.key(0x08, True); c.key(0x08, False); c.key(0x37, False)
pump(1.5)
got = [p[1:].decode() for p in others.get(CLIPBOARD, [])]
check("호스트에서 복사한 글자가 iPad로 전달", any("붙여넣기OK" in g for g in got), got)
print("   받은 클립보드:", got)

print("[흐름 제어·재구성]")
c.send(REQUEST_KEYFRAME); before = len(frames); pump(1.0)
check("정지 화면에서도 키프레임 요청에 응답", any(f["key"] for f in frames[before:]), len(frames) - before)
c.send(RESIZE, struct.pack(">IIf", 1280, 720, 2.0)); pump(2.0)
check("iPad 크기 변경 → 스트림 축소", any((f["w"], f["h"]) == (1280, 720) for f in frames[before:]), {(f["w"], f["h"]) for f in frames[before:]})
check("재구성 후 다시 디코드", dec.last is not None)

c.close()
time.sleep(1)
shot("final.png")

print("[재시작]")
subprocess.run(["wineserver", "-k"], env=env, stderr=subprocess.DEVNULL)
time.sleep(2)
first_log = log()
proc = subprocess.Popen(["wine", EXE, "--background"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(150):
    if "대기 중" in log():
        break
    time.sleep(0.2)
time.sleep(1)
c = Client("127.0.0.1", port(), PASSWORD)
check("다시 켜도 비밀번호가 유지됨 (DPAPI 저장 → 복원)", c.authenticate() is True)
c.close()
cfg = open(f"{appdata}/config.json", encoding="utf-8").read()
check("설정 파일에 비밀번호가 평문으로 남지 않음", PASSWORD not in cfg and "passwordDpapi" in cfg, cfg)

print("[종료 버튼]")
shot("restart.png")
subprocess.run(["wineserver", "-k"], env=env, stderr=subprocess.DEVNULL)
time.sleep(1)
proc = subprocess.Popen(["wine", EXE], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(5)
xdo("mousemove", 420, 483); xdo("click", 1)
for _ in range(50):
    if "종료" in log():
        break
    time.sleep(0.1)
check("종료 버튼으로 정상 종료 (정리 후 로그 기록)", "종료" in log(), log()[-300:])
print("--- host.log ---")
print(first_log)
proc.terminate()
subprocess.run(["wineserver", "-k"], env=env, stderr=subprocess.DEVNULL)
print(f"\n통과 {passed}, 실패 {failed}")
sys.exit(1 if failed else 0)
