#!/usr/bin/env python3
"""Compare Chromium launch flags: GPU feature status, page load, scrolling
and 2D canvas throughput, with per-process CPU.

Drives a throwaway Chromium profile over the DevTools protocol on a pipe
(no listening debug port) and serves generated test pages on 127.0.0.1 only.
Headless by default, so it measures Chromium's raster/composite path on
Panfrost without needing the screen on; --wayland opens a real window on the
session instead (the panel must be on: KWin sends no frame callbacks while
DPMS is off). Extra Chromium flags follow `--`; the installed
/etc/chromium/*.conf flags are prepended unless --no-system-flags.
See README.md for what the numbers do and do not show.
"""

import argparse
import base64
import json
import os
import queue
import random
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dc1perf as P  # noqa: E402

CHROMIUM = "/usr/lib/chromium/chromium"
HZ = os.sysconf("SC_CLK_TCK")
RAF = ("window.__frames=[];window.__rec=false;"
       "(function t(n){if(window.__rec)__frames.push(n);requestAnimationFrame(t)})(0);")

SCROLL = """<!doctype html><meta charset=utf-8><title>scroll</title><style>
body{font:16px/1.5 sans-serif;margin:0 auto;max-width:900px;padding:12px;background:#fafafa}
.card{background:#fff;border-radius:12px;box-shadow:0 2px 8px rgba(0,0,0,.25);margin:16px 0;
padding:16px;display:flex;gap:16px}.card img{width:160px;height:120px;border-radius:8px}
.bar{background:linear-gradient(135deg,#ddd,#888);height:40px;border-radius:20px}</style>
<div id=root></div><script>
const c=document.createElement('canvas');c.width=320;c.height=240;const x=c.getContext('2d');
const im=[];for(let k=0;k<8;k++){x.fillStyle='#fff';x.fillRect(0,0,320,240);
for(let i=0;i<60;i++){x.fillStyle=`hsl(${(i*37+k*50)%360},40%,${30+i%50}%)`;x.beginPath();
x.arc((i*53+k*17)%320,(i*29+k*31)%240,10+i%30,0,7);x.fill()}im.push(c.toDataURL('image/jpeg',.85))}
const L='Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor. ';let h='';
for(let i=0;i<400;i++)h+=`<div class=card><img src="${im[i%8]}"><div><h2>Item ${i}</h2>
<p>${L.repeat(2+i%4)}</p><div class=bar></div></div></div>`;root.innerHTML=h;""" + RAF + "</script>"

CANVAS_HEAD = """<!doctype html><meta charset=utf-8><style>html,body{margin:0;overflow:hidden}
</style><canvas id=c></canvas><script>const N=+new URLSearchParams(location.search).get('n');
const cv=document.getElementById('c'),d=devicePixelRatio;cv.width=innerWidth*d;
cv.height=innerHeight*d;cv.style.width=innerWidth+'px';const g=cv.getContext('2d'),
W=cv.width,H=cv.height;let s=7;const r=()=>(s=s*16807%2147483647)/2147483647;const P=[];
for(let i=0;i<N;i++)P.push({x:r()*W,y:r()*H,vx:(r()-.5)*6,vy:(r()-.5)*6,s:8+r()*40,k:i%6,
a:r()*6,c:`hsl(${r()*360|0},50%,${20+r()*60|0}%)`});const mv=p=>{p.x+=p.vx;p.y+=p.vy;
if(p.x<0||p.x>W)p.vx=-p.vx;if(p.y<0||p.y>H)p.vy=-p.vy};""" + RAF

# MotionMark-like fixed-complexity scenes: path geometry vs. image blits.
PATHS = CANVAS_HEAD + """(function f(){g.fillStyle='#fff';g.fillRect(0,0,W,H);for(const p of P){mv(p);
g.lineWidth=2;g.strokeStyle=g.fillStyle=p.c;g.beginPath();if(p.k%3==0){g.arc(p.x,p.y,p.s,0,6.3);
g.fill()}else if(p.k%3==1){g.moveTo(p.x,p.y);g.bezierCurveTo(p.x+p.s,p.y-p.s,p.x-p.s,p.y+2*p.s,
p.x+p.s,p.y+p.s);g.stroke()}else{g.rect(p.x,p.y,p.s,p.s*.6);g.stroke()}}requestAnimationFrame(f)})()
</script>"""
IMAGES = CANVAS_HEAD + """const sp=[];for(let k=0;k<6;k++){const o=new OffscreenCanvas(96,96),
x=o.getContext('2d'),q=x.createRadialGradient(48,48,4,48,48,48);q.addColorStop(0,`hsl(${k*60},60%,80%)`);
q.addColorStop(1,`hsl(${k*60},60%,20%)`);x.fillStyle=q;x.beginPath();x.arc(48,48,46,0,7);x.fill();
x.fillStyle='#000';x.font='bold 40px sans-serif';x.fillText('A'+k,14,62);sp.push(o.transferToImageBitmap())}
let n=0;(function f(){g.setTransform(1,0,0,1,0,0);g.fillStyle='#eee';g.fillRect(0,0,W,H);
for(const p of P){mv(p);p.a+=.03;const c=Math.cos(p.a),z=Math.sin(p.a);g.setTransform(c,z,-z,c,p.x,p.y);
g.drawImage(sp[p.k],-48,-48)}g.setTransform(1,0,0,1,0,0);g.fillStyle='#000';g.font='32px sans-serif';
for(let i=0;i<20;i++)g.fillText('frame '+n+++' '+i,20,40+i*40);requestAnimationFrame(f)})()</script>"""


def heavy_page():
    rnd = random.Random(1)
    col = lambda: f"#{rnd.randrange(1 << 24):06x}"  # noqa: E731
    lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod. " * 4
    out = ["<!doctype html><meta charset=utf-8><title>heavy</title><style>"]
    out += [f".c{i}{{color:{col()};padding:{i % 7}px;border:1px solid {col()};"
            f"border-radius:{i % 9}px}}" for i in range(400)]
    out.append("td{border:1px solid #999;padding:2px 4px}</style>")
    for s in range(60):
        out.append(f"<h2>Section {s}</h2>")
        out += [f"<p class=c{(s * 10 + p) % 400}>{lorem}<b>b</b> <a href=#>a</a></p>" for p in range(10)]
        out.append("<table>" + "".join("<tr>" + "".join(f"<td>{rnd.random():.4f}" for _ in range(8))
                                       for _ in range(20)) + "</table>")
        out.append("<svg width=600 height=120>" + "".join(
            f"<circle cx={rnd.randrange(600)} cy={rnd.randrange(120)} r={rnd.randrange(3, 20)} "
            f"fill='{col()}' opacity=.6 />" for _ in range(40)) + "</svg>")
    return "\n".join(out)


PAGES = {"/scroll.html": SCROLL, "/paths.html": PATHS, "/images.html": IMAGES}


def serve():
    pages = dict(PAGES, **{"/heavy.html": heavy_page()})

    class H(SimpleHTTPRequestHandler):
        def do_GET(self):
            body = pages.get(self.path.split("?")[0])
            if body is None:
                self.send_error(404)
                return
            data = body.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *_):
            pass

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    P.on_exit(srv.shutdown)
    return f"http://127.0.0.1:{srv.server_address[1]}"


class Browser:
    """Chromium with --remote-debugging-pipe (fd 3 commands, fd 4 replies)."""

    def __init__(self, flags, env):
        self.profile = tempfile.mkdtemp(prefix="dc1-chromium-bench-")
        P.on_exit(shutil.rmtree, self.profile, ignore_errors=True)
        cmd_r, cmd_w = os.pipe()
        rep_r, rep_w = os.pipe()

        def child_fds():
            os.dup2(cmd_r, 3)
            os.dup2(rep_w, 4)
        args = [CHROMIUM, f"--user-data-dir={self.profile}", "--remote-debugging-pipe",
                "--no-first-run", "--no-default-browser-check", "--disable-sync",
                "--disable-background-networking", "--disable-component-update",
                "--password-store=basic", *flags, "about:blank"]
        self.proc = subprocess.Popen(args, env=env, pass_fds=(3, 4), preexec_fn=child_fds,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                     start_new_session=True)
        P.on_exit(self.stop)
        os.close(cmd_r)
        os.close(rep_w)
        self.wfd, self.rfd = cmd_w, rep_r
        self.next_id, self.waiting, self.events = 0, {}, queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        buf = b""
        while True:
            chunk = os.read(self.rfd, 1 << 20)
            if not chunk:
                return
            buf += chunk
            while b"\0" in buf:
                raw, buf = buf.split(b"\0", 1)
                msg = json.loads(raw)
                box = self.waiting.pop(msg.get("id"), None)
                (box or self.events).put(msg)

    def send(self, method, params=None, session=None, timeout=60):
        self.next_id += 1
        box = queue.Queue()
        self.waiting[self.next_id] = box
        msg = {"id": self.next_id, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        os.write(self.wfd, json.dumps(msg).encode() + b"\0")
        try:
            reply = box.get(timeout=timeout)
        except queue.Empty:
            P.die(f"{method}: no reply in {timeout}s (window not visible or panel off?)")
        if "error" in reply:
            P.die(f"{method}: {reply['error']}")
        return reply.get("result", {})

    def wait_event(self, name, session, timeout=60):
        end = time.time() + timeout
        while time.time() < end:
            try:
                msg = self.events.get(timeout=max(0.05, end - time.time()))
            except queue.Empty:
                break
            if msg.get("method") == name and msg.get("sessionId") == session:
                return
        P.die(f"timed out waiting for {name}")

    def pids(self):
        children = {}
        for d in os.listdir("/proc"):
            if d.isdigit():
                try:
                    ppid = int(open(f"/proc/{d}/stat").read().rsplit(")", 1)[1].split()[1])
                    children.setdefault(ppid, []).append(int(d))
                except OSError:
                    pass
        out, todo = [], [self.proc.pid]
        while todo:
            pid = todo.pop()
            out.append(pid)
            todo += children.get(pid, [])
        return out

    def cpu(self):
        """CPU ticks per Chromium process type (browser, gpu-process, renderer...)."""
        res = {}
        for pid in self.pids():
            try:
                words = open(f"/proc/{pid}/cmdline").read().replace("\0", " ").split()
                kind = next((w[7:] for w in words if w.startswith("--type=")), "browser")
                if words and words[0].endswith("crashpad_handler"):
                    kind = "crashpad"
                res[kind] = res.get(kind, 0) + P.proc_cpu_ticks(pid)
            except (OSError, IndexError):
                pass
        return res

    def stop(self):
        if self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.proc.wait()


def system_flags():
    """CHROMIUM_FLAGS exactly as Alpine's launcher builds them."""
    out = subprocess.run(["sh", "-c", 'for f in /etc/chromium/*.conf; do [ -f "$f" ] && . "$f"; '
                          'done; printf "%s" "${CHROMIUM_FLAGS:-}"'],
                         capture_output=True, text=True, check=True).stdout
    return out.split()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--wayland", action="store_true",
                    help="open a real window on the session (panel must be on)")
    ap.add_argument("--no-system-flags", action="store_true",
                    help="do not prepend the flags from /etc/chromium/*.conf")
    ap.add_argument("--seconds", type=float, default=5, help="canvas window per scene")
    ap.add_argument("--screenshots", metavar="DIR",
                    help="save PNGs of the loaded heavy and scroll pages for pixel comparison")
    ap.add_argument("flags", nargs="*", help="extra Chromium flags (after --)")
    a = ap.parse_args()
    if not os.access(CHROMIUM, os.X_OK):
        P.die(f"{CHROMIUM} is not installed")
    P.lock()
    # Headless still needs the session's Wayland socket: without it ANGLE's
    # EGL display falls back to X11 and the GPU process exits.
    env = P.session_env()
    flags = [] if a.no_system_flags else system_flags()
    if a.wayland:
        if P.dpms() == "Off":
            P.die("panel is off (DPMS); KWin will not paint a Wayland window")
    else:
        flags = ["--headless=new", "--window-size=857,1143",
                 "--force-device-scale-factor=1.4"] + flags
    flags += a.flags
    P.context()
    print("# flags " + " ".join(flags))
    base = serve()
    b = Browser(flags, env)
    time.sleep(3)
    gpu = b.send("SystemInfo.getInfo")["gpu"]
    dev = (gpu.get("devices") or [{}])[0]
    print(f"gpu renderer={P.word(dev.get('deviceString'))} "
          f"gl={P.word(gpu['auxAttributes'].get('glImplementationParts'))} " +
          " ".join(f"{k}={v}" for k, v in sorted(gpu["featureStatus"].items())))
    page = next(t for t in b.send("Target.getTargets")["targetInfos"] if t["type"] == "page")
    s = b.send("Target.attachToTarget", {"targetId": page["targetId"], "flatten": True})["sessionId"]
    for dom in ("Page", "Runtime", "Network"):
        b.send(f"{dom}.enable", session=s)
    b.send("Network.setCacheDisabled", {"cacheDisabled": True}, session=s)

    def js(expr):
        return b.send("Runtime.evaluate", {"expression": expr, "returnByValue": True},
                      session=s)["result"].get("value")

    def nav(path):
        b.send("Page.navigate", {"url": base + path}, session=s)
        b.wait_event("Page.loadEventFired", s)

    def shot(name):
        if a.screenshots:
            os.makedirs(a.screenshots, exist_ok=True)
            data = b.send("Page.captureScreenshot", {"format": "png"}, session=s)["data"]
            with open(os.path.join(a.screenshots, name + ".png"), "wb") as f:
                f.write(base64.b64decode(data))

    def window(fn):
        c0, t0 = b.cpu(), time.monotonic()
        fn()
        c1, dt = b.cpu(), time.monotonic() - t0
        use = {k: 100 * (c1[k] - c0.get(k, 0)) / HZ / dt for k in c1}
        return f"cpu_pct={sum(use.values()):.0f} " + " ".join(
            f"{k}={v:.0f}" for k, v in sorted(use.items()) if k != "crashpad")

    def frames():
        ts = js("window.__rec=false;window.__frames")
        return [y - x for x, y in zip(ts, ts[1:])]

    loads, fcps = [], []
    for i in range(4):
        nav(f"/heavy.html?{i}")
        time.sleep(0.5)
        r = js("[performance.getEntriesByType('navigation')[0].loadEventEnd,"
               "(performance.getEntriesByName('first-contentful-paint')[0]||{}).startTime]")
        if i:  # the first load warms the renderer process
            loads.append(r[0])
            fcps.append(r[1] or 0)
    P.summary("load_ms", loads, "{:.0f}")
    P.summary("fcp_ms", fcps, "{:.0f}")
    js("scrollTo(0,0)")
    time.sleep(0.5)
    shot("heavy")

    nav("/scroll.html")
    time.sleep(2)
    for rep in range(2):
        js("scrollTo(0,0);window.__frames=[];window.__rec=true")
        time.sleep(0.5)
        cpu = window(lambda: b.send("Input.synthesizeScrollGesture", {
            "x": 300, "y": 400, "yDistance": -8000, "speed": 2400,
            "gestureSourceType": "mouse"}, session=s))
        iv = frames()
        P.summary(f"scroll_frame_ms rep={rep}", iv)
        print(f"scroll_late rep={rep} over25ms={sum(x > 25 for x in iv)} {cpu}")
    js("scrollTo(0,3000)")
    time.sleep(1)
    shot("scroll")

    for path, n in (("paths", 300), ("paths", 1500), ("images", 500), ("images", 2000)):
        nav(f"/{path}.html?n={n}")
        time.sleep(1.5)
        js("window.__frames=[];window.__rec=true")
        cpu = window(lambda: time.sleep(a.seconds))
        iv = frames()
        fps = 1000 * len(iv) / sum(iv) if iv else 0
        print(f"canvas scene={path} n={n} fps={fps:.1f} "
              f"p95_ms={P.pct(iv, .95) if iv else 0:.1f} {cpu}")


if __name__ == "__main__":
    P.run(main)
