#!/usr/bin/env python3
# TRANSITIONAL SCAFFOLD — the real-browser (CUA-style) end-to-end gate for tidepool-fire, built to evaporate
# with serve.py once the transport layer speaks WebTransport/QUIC to the browser directly.
#
# Prerequisites already running: the UDP game server (default :7000) and serve.py (default :8787).
# Drives a real headful Firefox (geckodriver + W3C WebDriver HTTP, no selenium/playwright package) through
# join -> WELCOME -> MOVE, and asserts the end-to-end loop is live:
#   - the #join panel hides and a "on the air" system message appears (server WELCOME round-tripped),
#   - serve.py's /stats shows ~20 S_TICK_END per second for the joined player (the 20 tps tick model),
#   - holding a movement key moves our own avatar: the position the server reports in S_TICK_END advances
#     and the move sequence is acked (join -> see -> play, not just a connected socket),
#   - the client stays connected (no "Lost the connection" modal).
# Prints PASS/FAIL and a final line GATE_PASS / GATE_FAIL; exit 0 only on pass. Saves a screenshot.
import json
import subprocess
import sys
import time
import urllib.request

GECKO = "/home/setup/.local/bin/geckodriver"
WD = "http://127.0.0.1:4444"
APP = "http://127.0.0.1:8787"
SHOT = sys.argv[1] if len(sys.argv) > 1 else "/tmp/claude-1000/s/633613458225/scratchpad/gate_shot.png"


def wd(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(WD + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read().decode())


def stats():
    with urllib.request.urlopen(APP + "/stats", timeout=10) as r:
        return json.loads(r.read().decode())


def start_gecko():
    p = subprocess.Popen([GECKO, "--port", "4444"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(50):
        try:
            urllib.request.urlopen(WD + "/status", timeout=2); return p
        except Exception:
            time.sleep(0.2)
    raise RuntimeError("geckodriver did not come up")


def session():
    caps = {"capabilities": {"alwaysMatch": {"browserName": "firefox", "moz:firefoxOptions": {"args": []}}}}
    return wd("POST", "/session", caps)["value"]["sessionId"]


def ex(sid, script, args=None):
    return wd("POST", f"/session/{sid}/execute/sync", {"script": script, "args": args or []})["value"]


def wait(sid, script, deadline_s, want=True):
    end = time.time() + deadline_s
    while time.time() < end:
        try:
            if ex(sid, script) == want:
                return True
        except Exception:
            pass
        time.sleep(0.25)
    return False


def main():
    results = []

    def check(name, ok):
        results.append((name, bool(ok)))
        print(("PASS " if ok else "FAIL ") + name, flush=True)

    gecko = start_gecko()
    sid = None
    try:
        sid = session()
        wd("POST", f"/session/{sid}/url", {"url": APP + "/"})
        check("page loaded (#join-name present)",
              wait(sid, "return !!document.getElementById('join-name');", 30))
        # Join as a named angler, exactly as a human would submit the form.
        ex(sid, "var n=document.getElementById('join-name'); n.value='GateAngler';"
                "document.getElementById('join-form').requestSubmit();")
        check("joined (#join hidden)",
              wait(sid, "return document.getElementById('join').classList.contains('hidden');", 15))
        check("server WELCOME round-tripped ('on the air' in feed)",
              wait(sid, "var f=document.getElementById('feed');"
                        "return !!f && /on the air/i.test(f.textContent);", 15))
        # Drive a real MOVE and watch our own avatar move: hold 'a' (west, onto walkable grass; east is
        # water, blocked at the shore) and measure both the tick stream and the position the server reports.
        before = stats()
        bx, by, bseq = before["move"]["x"], before["move"]["y"], before["move"]["seq"]
        ex(sid, "window.dispatchEvent(new KeyboardEvent('keydown',{key:'a'}));")
        t0 = time.time(); time.sleep(3.0); dt = time.time() - t0
        ex(sid, "window.dispatchEvent(new KeyboardEvent('keyup',{key:'a'}));")
        after = stats()
        rate = (after["tick_end"] - before["tick_end"]) / dt
        print(f"  TICK_END rate = {rate:.1f}/s over {dt:.1f}s (expect ~20)", flush=True)
        check("tick stream live at ~20/s (15<=rate<=25)", 15.0 <= rate <= 25.0)
        ax, ay, aseq = after["move"]["x"], after["move"]["y"], after["move"]["seq"]
        moved = abs(ax - bx) + abs(ay - by)
        print(f"  avatar moved {moved:.1f} units ({bx:.0f},{by:.0f} -> {ax:.0f},{ay:.0f}); "
              f"moveSeq {bseq} -> {aseq}", flush=True)
        check("avatar moved on MOVE (position advanced and moveSeq acked)", moved > 1.0 and aseq > bseq)
        check("still connected (no 'Lost the connection' modal)",
              not ex(sid, "var m=document.getElementById('modal');"
                          "return !!m && !m.classList.contains('hidden') && /Lost the connection/.test(m.textContent);"))
        # Screenshot of the live, played client.
        try:
            png = wd("GET", f"/session/{sid}/screenshot")["value"]
            import base64
            with open(SHOT, "wb") as fh:
                fh.write(base64.b64decode(png))
            print(f"  screenshot: {SHOT}", flush=True)
        except Exception as e:
            print(f"  screenshot failed: {e}", flush=True)
    finally:
        if sid:
            try:
                wd("DELETE", f"/session/{sid}")
            except Exception:
                pass
        gecko.terminate()

    ok = results and all(v for _, v in results)
    print("GATE_PASS" if ok else "GATE_FAIL", flush=True)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
