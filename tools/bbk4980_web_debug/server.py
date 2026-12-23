#!/usr/bin/env python3
"""Local interactive BBK4980 (gam4980) UI harness for reproducing key issues."""
import ctypes
import io
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
from PIL import Image

ROOT = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(ROOT))
ROMDIR = (sys.argv[1] if len(sys.argv) > 1 else None) or os.environ.get("BK4980_ROMDIR") \
         or os.path.join(REPO, "Rom", "BBK4980")
PORT = int(os.environ.get("BK4980_PORT", "18765"))
GAMEDIR = os.path.join(ROMDIR, "games")
DEFAULT_GAME = "伏魔记.gam"

lib = ctypes.CDLL(os.path.join(ROOT, "libbk4980.dylib"))
lib.bbk_init.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
lib.bbk_init.restype = ctypes.c_int
lib.bbk_step.argtypes = [ctypes.c_int]
lib.bbk_key.argtypes = [ctypes.c_uint8]
lib.bbk_lcd.argtypes = [ctypes.c_void_p]
lib.bbk_save.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
lib.bbk_save.restype = ctypes.c_int
lib.bbk_load.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
lib.bbk_load.restype = ctypes.c_int
lib.bbk_frames.restype = ctypes.c_ulonglong
lib.bbk_shutdown.restype = ctypes.c_int
lib.bbk_recover.restype = ctypes.c_int

lock = threading.Lock()
running = True
game = DEFAULT_GAME
log = []
lcd_buf = (ctypes.c_uint8 * 1920)()

def _fnv():
    h = 2166136261
    for b in lcd_buf:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return "%08x" % h

def init_core(game_name):
    global game, lcd_buf
    with lock:
        gpath = os.path.join(GAMEDIR, game_name) if game_name else None
        rc = lib.bbk_init(ROMDIR.encode(), gpath.encode() if gpath else None)
        lib.bbk_lcd(lcd_buf)
        game = game_name or ""
        log.clear()
        log_event("init", "ROM=%s game=%s rc=%d" % (ROMDIR, game, rc))
        return rc

def log_event(kind, detail):
    log.append({"t": round(time.time(), 3), "frame": lib.bbk_frames(),
                "kind": kind, "detail": detail, "hash": _fnv()})
    if len(log) > 300:
        del log[:-300]

def loop():
    global running
    last = time.monotonic()
    acc = 0.0
    while True:
        now = time.monotonic()
        dt = min(now - last, 0.25)
        last = now
        with lock:
            if running and lib.bbk_shutdown():
                running = False
                log_event("dismiss", "BRK_HOOK 请求 shutdown → 退出模拟器（与 App 一致）")
            if running:
                acc += dt
                frames = int(acc * 60)
                if frames > 0:
                    acc -= frames / 60.0
                    lib.bbk_step(frames)
                    lib.bbk_lcd(lcd_buf)
        time.sleep(0.005)

init_core(DEFAULT_GAME)
threading.Thread(target=loop, daemon=True).start()

HTML = r"""<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<title>BBK4980 交互调试模拟器</title>
<style>
:root{--bg:#14161a;--panel:#1e2228;--key:#393e46;--fn:#575d68;--fg:#e8eaed;--accent:#ffb300}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.4 -apple-system,BlinkMacSystemFont,sans-serif;padding:14px}
.wrap{display:flex;gap:16px;align-items:flex-start;flex-wrap:wrap}
.lcdframe{background:#0b0d10;padding:10px;border:1px solid #30343a;border-radius:8px;display:inline-block}
canvas{image-rendering:pixelated;display:block;background:#e7ebd9;border-radius:2px}
.meta{display:flex;gap:12px;margin-top:8px;color:#9aa0a8;font-family:ui-monospace,monospace;font-size:12px}
.controls{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px;align-items:center}
button{font:inherit;cursor:pointer;border:0;border-radius:5px;color:var(--fg);background:var(--key);padding:7px 10px;user-select:none}
button:active{background:var(--accent);color:#000}
select{background:var(--panel);color:var(--fg);border:1px solid #3a4048;border-radius:5px;padding:6px}
.kb{background:var(--panel);padding:10px;border-radius:8px;border:1px solid #30343a}
.row{display:flex;gap:3px;margin-bottom:3px}
.row .fn{flex:1;background:var(--fn);min-width:0}
.row .k{flex:1;background:var(--key);min-width:0}
h3{margin:0 0 8px;font-size:13px;color:#c7cbd1}
.logbox{margin-top:12px;width:100%;max-width:1080px;background:var(--panel);border:1px solid #30343a;border-radius:8px;padding:10px;height:190px;overflow:auto;font-family:ui-monospace,monospace;font-size:11px}
.logline{white-space:pre-wrap;border-bottom:1px solid #2a2e34;padding:2px 0}
.logline.key{color:#ffd27f}
</style></head><body>
<div class="wrap">
<div>
<div class="lcdframe"><canvas id="lcd" width="636" height="384"></canvas>
<div class="meta"><span id="frame">frame 0</span><span id="hash">hash --------</span><span id="game"></span></div></div>
<div class="controls">
<button id="pause">暂停</button><button id="reset">重启</button>
<button id="dump">保存当前状态快照</button>
<label>游戏：<select id="gamems"></select></label>
<span id="status"></span>
</div>
<h3 style="margin-top:14px">虚拟键盘（与 App 4980 键位一致）</h3>
<div class="kb" id="kb"></div>
</div>
<div class="logbox" id="logbox"></div>
</div>
<script>
const ROWS = [
  {cls:'fn', keys:[['目录',0x01],['双解',0x02],['十万',0x03],['汉英',0x04],['对话',0x05],['下载',0x06],['发音',0x07]]},
  {cls:'k', keys:[['1',0x08],['2',0x09],['3',0x0a],['4',0x0b],['5',0x0c],['6',0x0d],['7',0x0e],['8',0x0f],['9',0x30],['0',0x31]]},
  {cls:'k', keys:[['Q',0x10],['W',0x11],['E',0x12],['R',0x13],['T',0x14],['Y',0x15],['U',0x16],['I',0x17],['O',0x32],['P',0x33],['空格',0x36]]},
  {cls:'k', keys:[['A',0x18],['S',0x19],['D',0x1a],['F',0x1b],['G',0x1c],['H',0x1d],['J',0x1e],['K',0x1f],['L',0x34],['↑',0x35],['PgUp',0x3a]]},
  {cls:'k', keys:[['输入法',0x20],['Z',0x21],['X',0x22],['C',0x23],['V',0x24],['B',0x25],['N',0x26],['M',0x27],['←',0x37],['→',0x39]]},
  {cls:'k', keys:[['中英',0x28],['帮助',0x29],['查找',0x2a],['插入',0x2b],['修改',0x2c],['删除',0x2d],['跳出',0x2e],['输入',0x2f],['↓',0x38],['PgDn',0x3b]]},
];
const kb = document.getElementById('kb');
for (const r of ROWS) {
  const div = document.createElement('div'); div.className = 'row';
  for (const [label, code] of r.keys) {
    const b = document.createElement('button'); b.className = r.cls; b.textContent = label;
    b.title = '0x' + code.toString(16).padStart(2,'0');
    b.onclick = () => sendKey(code, label);
    div.appendChild(b);
  }
  kb.appendChild(div);
}
function sendKey(code, label){
  const url = '/key?code=' + code + '&label=' + encodeURIComponent(label);
  try { fetch(url).then(r=>r.json()).then(refresh).catch(()=>{ new Image().src = url; }); }
  catch(e) { new Image().src = url; }
}
const canvas = document.getElementById('lcd'), ctx = canvas.getContext('2d');
const img = new Image();
function refresh(){
  img.src = '/lcd.png?t=' + Date.now();
  fetch('/state.json').then(r=>r.json()).then(s=>{
    document.getElementById('frame').textContent = 'frame ' + s.frame;
    document.getElementById('hash').textContent = 'hash ' + s.hash;
    document.getElementById('game').textContent = s.game;
    document.getElementById('status').textContent = s.shutdown ? '核心已 shutdown（按键无效）'
      : (s.running ? '运行中' : '已暂停');
    const box = document.getElementById('logbox');
    box.innerHTML = s.log.slice().reverse().map(e =>
      `<div class="logline ${e.kind==='key'?'key':''}">[f${e.frame}] ${e.kind} ${e.detail} hash=${e.hash}</div>`).join('');
  });
}
img.onload = () => ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
setInterval(() => { img.src = '/lcd.png?t=' + Date.now(); }, 120);
setInterval(refresh, 600);
document.getElementById('pause').onclick = () => fetch('/pause').then(refresh);
document.getElementById('reset').onclick = () => fetch('/reset').then(refresh);
document.getElementById('dump').onclick = () => fetch('/dump').then(r=>r.json()).then(d=>{
  document.getElementById('status').textContent = 'saved ' + d.state + ' / ' + d.png;
  refresh();
});
fetch('/games').then(r=>r.json()).then(gs=>{
  const sel = document.getElementById('gamems');
  for (const g of gs) { const o = document.createElement('option'); o.value=g; o.textContent=g; sel.appendChild(o); }
  sel.value = '%GAME%';
  sel.onchange = () => fetch('/game?name=' + encodeURIComponent(sel.value)).then(refresh);
});
refresh();
</script></body></html>"""

class H(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def send(self, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path == "/":
            self.send(HTML.replace("%GAME%", game), "text/html; charset=utf-8")
        elif u.path == "/lcd.png":
            with lock:
                raw = bytes(lcd_buf)
            img = Image.new("RGB", (159, 96), (231, 235, 217))
            for y in range(96):
                row = raw[y*20:(y+1)*20]
                for x in range(159):
                    if (row[x >> 3] >> (7 - (x & 7))) & 1:
                        img.putpixel((x, y), (20, 30, 20))
            out = io.BytesIO()
            img.save(out, "PNG")
            self.send(out.getvalue(), "image/png")
        elif u.path == "/state.json":
            with lock:
                self.send(json.dumps({"frame": lib.bbk_frames(), "hash": _fnv(),
                                      "game": game, "running": running,
                                      "shutdown": bool(lib.bbk_shutdown()),
                                      "log": log[-60:]}))
        elif u.path == "/games":
            self.send(json.dumps(sorted(f for f in os.listdir(GAMEDIR) if f.endswith(".gam"))))
        elif u.path == "/key":
            self.handle_key(q)
        elif u.path == "/pause":
            self.handle_pause()
        elif u.path == "/reset":
            self.handle_reset()
        elif u.path == "/game":
            self.handle_game(q)
        elif u.path == "/dump":
            self.handle_dump()
        else:
            self.send("{}")
    def handle_key(self, q):
        code = int(q.get("code", ["0"])[0], 0)
        label = q.get("label", [""])[0]
        with lock:
            before = _fnv()
            lib.bbk_key(code)
            lib.bbk_lcd(lcd_buf)
            log_event("key", "%s 0x%02x (before=%s)" % (label, code, before))
        self.send(json.dumps({"ok": True, "hash": _fnv()}))
    def handle_pause(self):
        global running
        running = not running
        log_event("pause", str(running))
        self.send(json.dumps({"running": running}))
    def handle_reset(self):
        rc = init_core(game)
        self.send(json.dumps({"rc": rc}))
    def handle_game(self, q):
        name = q.get("name", [DEFAULT_GAME])[0]
        rc = init_core(name)
        self.send(json.dumps({"rc": rc, "game": game}))
    def handle_dump(self):
        with lock:
            state = os.path.join(ROOT, "dump.state")
            flash = os.path.join(ROOT, "dump.flash")
            ok = lib.bbk_save(state.encode(), flash.encode())
            lib.bbk_lcd(lcd_buf)
            raw = bytes(lcd_buf)
        img = Image.new("RGB", (159, 96), (231, 235, 217))
        for y in range(96):
            row = raw[y*20:(y+1)*20]
            for x in range(159):
                if (row[x >> 3] >> (7 - (x & 7))) & 1:
                    img.putpixel((x, y), (20, 30, 20))
        png = os.path.join(ROOT, "dump.png")
        img.resize((636, 384), Image.NEAREST).save(png)
        with open(os.path.join(ROOT, "dump.log"), "w") as f:
            json.dump({"frame": lib.bbk_frames(), "hash": _fnv(), "game": game,
                       "shutdown": bool(lib.bbk_shutdown()),
                       "save_ok": ok, "log": log}, f, ensure_ascii=False, indent=2)
        log_event("dump", "%s %s" % (state, png))
        self.send(json.dumps({"state": state, "flash": flash, "png": png, "ok": ok}))
    def do_POST(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path == "/key": self.handle_key(q)
        elif u.path == "/pause": self.handle_pause()
        elif u.path == "/reset": self.handle_reset()
        elif u.path == "/game": self.handle_game(q)
        elif u.path == "/dump": self.handle_dump()
        else: self.send("{}")

if __name__ == "__main__":
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    print("BBK4980 UI harness on http://127.0.0.1:%d/ game=%s" % (PORT, game), flush=True)
    srv.serve_forever()
