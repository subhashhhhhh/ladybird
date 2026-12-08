#!/usr/bin/env python3
# TESTER-OWNED. Test pages for the LAD-10 suite, served on 127.0.0.1 only.
#
# Usage: lad10_server.py <port-file> <request-log>
# Writes the port it listens on to <port-file>, and one line per request ("<path>") to <request-log>.

import http.server
import socketserver
import struct
import sys
import time
import zlib


def png(width, height, rgba):
    raw = b"".join(b"\x00" + bytes(rgba) * width for _ in range(height))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


RED_ICON = png(16, 16, (255, 0, 0, 255))

UNICODE_TITLE = "Ünïcødé 😀 &amp; &lt;tags&gt; ✓"


def page(title, body="", head=""):
    return f"<!DOCTYPE html><html><head><meta charset=utf-8><title>{title}</title>{head}</head><body>{body}</body></html>"


PAINT_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Paint</title><style>
html, body { margin: 0; height: 100%; overflow: hidden; background: rgb(0, 255, 0); }
.m { position: fixed; width: 40px; height: 40px; }
</style></head><body>
<div class=m style="left:0;top:0;background:rgb(255,0,0)"></div>
<div class=m style="right:0;top:0;background:rgb(255,255,0)"></div>
<div class=m style="left:0;bottom:0;background:rgb(255,0,255)"></div>
<div class=m style="right:0;bottom:0;background:rgb(0,0,255)"></div>
<script>
function report(why) {
    const q = new URLSearchParams({ why, iw: innerWidth, ih: innerHeight, dpr: devicePixelRatio, sw: screen.width,
        sh: screen.height, aw: screen.availWidth, ah: screen.availHeight, sx: screenX, sy: screenY, ow: outerWidth,
        oh: outerHeight, vis: document.visibilityState });
    fetch('/report?' + q);
}
addEventListener('load', () => report('load'));
addEventListener('resize', () => report('resize'));
document.addEventListener('visibilitychange', () => report('visibility'));
let frames = 0;
(function tick() { frames++; requestAnimationFrame(tick); })();
setInterval(() => fetch('/raf?' + frames + '&sx=' + screenX + '&sy=' + screenY + '&vis=' + document.visibilityState), 500);
</script></body></html>"""

INPUT_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Input</title><style>
html, body { margin: 0; font: 16px/20px sans-serif; }
#text { position: absolute; left: 20px; top: 20px; width: 300px; height: 80px; }
#second { position: absolute; left: 20px; top: 120px; width: 300px; }
#box { position: absolute; left: 400px; top: 20px; width: 120px; height: 80px; background: rgb(0, 0, 255); }
#box:hover { background: rgb(255, 0, 0); }
#link { position: absolute; left: 400px; top: 120px; cursor: pointer; }
#tip { position: absolute; left: 400px; top: 160px; width: 120px; height: 40px; background: #ccc; }
#words { position: absolute; left: 20px; top: 170px; width: 340px; }
#tall { position: absolute; left: 0; top: 0; width: 4000px; height: 6000px; pointer-events: none; }
</style></head><body>
<div id=tall></div>
<textarea id=text></textarea>
<input id=second>
<div id=box></div>
<a id=link href="#linked">a link</a>
<div id=tip title="Tooltip text">tip</div>
<p id=words>alpha bravo charlie delta</p>
<script>
let seq = 0;
function send(kind, data) {
    const q = new URLSearchParams(Object.assign({ seq: seq++, kind, src: location.search.slice(1) }, data));
    fetch('/event?' + q, { keepalive: true });
}
const mods = e => (e.shiftKey ? 'S' : '') + (e.ctrlKey ? 'C' : '') + (e.altKey ? 'A' : '') + (e.metaKey ? 'M' : '');
for (const type of ['keydown', 'keyup'])
    addEventListener(type, e => {
        send(type, { key: e.key, code: e.code, mods: mods(e), repeat: e.repeat, target: e.target.id || e.target.tagName });
        if (e.metaKey && e.key === 's' && type === 'keydown') e.preventDefault();
    }, true);
addEventListener('input', e => send('input', { target: e.target.id, value: e.target.value, inputType: e.inputType }), true);
for (const type of ['mousedown', 'mouseup', 'click', 'dblclick', 'contextmenu', 'auxclick'])
    addEventListener(type, e => {
        send(type, { button: e.button, buttons: e.buttons, detail: e.detail, x: e.clientX, y: e.clientY, mods: mods(e), target: e.target.id || e.target.tagName });
        if (type === 'contextmenu') e.preventDefault();
    }, true);
let moves = 0;
addEventListener('mousemove', e => { moves++; send('mousemove', { x: e.clientX, y: e.clientY, buttons: e.buttons, n: moves }); }, true);
const box = document.getElementById('box');
box.addEventListener('mouseenter', () => send('boxenter', { color: getComputedStyle(box).backgroundColor }));
box.addEventListener('mouseleave', () => send('boxleave', { color: getComputedStyle(box).backgroundColor }));
document.documentElement.addEventListener('mouseleave', () => send('docleave', {}));
addEventListener('wheel', e => send('wheel', { dx: e.deltaX, dy: e.deltaY, mode: e.deltaMode }), { capture: true, passive: true });
addEventListener('scroll', () => send('scroll', { sx: scrollX, sy: scrollY }));
addEventListener('focus', () => send('focus', {}));
addEventListener('blur', () => send('blur', {}));
document.addEventListener('copy', () => send('copy', {}));
document.addEventListener('paste', e => send('paste', { text: e.clipboardData ? e.clipboardData.getData('text/plain') : '' }));
document.addEventListener('selectionchange', () => send('selection', { text: String(getSelection()) }));
addEventListener('hashchange', () => send('hash', { hash: location.hash }));
setInterval(() => send('state', { focus: document.hasFocus(), active: document.activeElement ? (document.activeElement.id || document.activeElement.tagName) : '', sy: scrollY, sx: scrollX }), 500);
</script></body></html>"""

PAGES = {
    "/a.html": page("Page A", "<p>A</p>"),
    "/b.html": page("Page B", "<p>B</p>"),
    "/c.html": page("Page C", "<p>C</p>"),
    "/unicode.html": page(UNICODE_TITLE, "<p>unicode</p>"),
    "/untitled.html": "<!DOCTYPE html><p>no title</p>",
    "/favicon.html": page("With favicon", "<p>icon</p>", "<link rel=icon href=/red.png>"),
    "/no-favicon.html": page("Without favicon", "<p>no icon</p>"),
    "/js-title.html": page("Before", "<script>setTimeout(() => { document.title = 'After script'; }, 500)</script>"),
    "/push-state.html": page("Push state", "<script>setTimeout(() => history.pushState({}, '', '/pushed-by-script'), 500)</script>"),
    "/fragment.html": page("Fragment", "<script>setTimeout(() => { location.hash = 'moved'; }, 500)</script>"),
    "/paint.html": PAINT_PAGE,
    "/input.html": INPUT_PAGE,
    "/ticker.html": page("Ticker", "<script>setInterval(() => fetch('/tick?' + Date.now()), 200)</script>"),
    "/reload-count.html": None,  # Built per request.
    # Asks before it's left (once the user has clicked in it, as browsers require), and says when it's really unloaded.
    "/beforeunload.html": page("Leave?", "<p style='height:100vh'>stay</p>",
                               "<script>addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = ''; fetch('/event?kind=beforeunload'); });"
                               "addEventListener('pagehide', () => navigator.sendBeacon('/event?kind=pagehide'));</script>"),
    # A button over the whole page that opens /paint.html in a popup 420x320 at 200,150 (paint.html reports its size
    # and position), and a link to /b.html with target=_blank.
    "/popup-opener.html": page("Opener", "<button id=open style='position:fixed;left:0;top:0;width:100%;height:50%' "
                               "onclick=\"fetch('/event?kind=popup&ok=' + !!window.open('/paint.html', 'pop', 'popup,width=420,height=320,left=200,top=150'))\">open</button>"
                               "<a id=blank href=/b.html target=_blank style='position:fixed;left:0;top:60%;font-size:40px'>blank</a>"),
    # /store.html?<value>: stores the value in a cookie and in localStorage, then reports what it stored. /peek.html?<who>
    # reports the cookie and localStorage it can see, as kind=peek&who=<who>&c=<cookie>&ls=<localStorage>.
    "/store.html": page("Store", "<script>const v = location.search.slice(1); document.cookie = 'k=' + v + '; max-age=3600; path=/';"
                                 "localStorage.setItem('k', v); fetch('/event?kind=stored&v=' + v + '&c=' + encodeURIComponent(document.cookie));"
                                 "document.title = 'Stored ' + v;</script>"),
    "/peek.html": page("Peek", "<script>const who = location.search.slice(1);"
                               "fetch('/event?kind=peek&who=' + who + '&c=' + encodeURIComponent(document.cookie) + '&ls=' + encodeURIComponent(localStorage.getItem('k') || ''));"
                               "document.title = 'Peeked ' + who;</script>"),
    # /heavy.html?<name>: a page with weight, the same every time: 4000 elements of text, a 1600x1200 canvas drawn
    # over, and 100000 objects kept by script. Titled "Heavy <name>" once built.
    "/heavy.html": page("Heavy", "<canvas id=c width=1600 height=1200></canvas><div id=d></div><script>"
                                 "const n = location.search.slice(1); const d = document.getElementById('d');"
                                 "for (let i = 0; i < 4000; i++) { const p = document.createElement('p'); p.textContent = 'Row ' + i + ' of a page with some weight to it'; d.appendChild(p); }"
                                 "const g = document.getElementById('c').getContext('2d');"
                                 "for (let i = 0; i < 2000; i++) { g.fillStyle = 'hsl(' + (i * 37 % 360) + ',70%,50%)'; g.fillRect(i * 13 % 1600, i * 7 % 1200, 60, 40); }"
                                 "window.kept = []; for (let i = 0; i < 100000; i++) window.kept.push({ i, s: 'item ' + i });"
                                 "document.title = 'Heavy ' + n;</script>"),
    # /named-ticker.html?<name>: titled "Ticker <name>", fetches /tick-<name> every 200 ms, so each tab's page can be
    # told apart in the request log.
    "/named-ticker.html": page("Ticker", "<script>const n = location.search.slice(1); document.title = 'Ticker ' + n; "
                                         "setInterval(() => fetch('/tick-' + n + '?' + Date.now()), 200)</script>"),
}
RELOAD_COUNT = {"n": 0}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, status, body, content_type="text/html; charset=utf-8", headers=()):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        path = self.path.split("?")[0]
        with open(sys.argv[2], "a") as log:
            log.write(self.path + "\n")
        if path == "/red.png":
            return self.send(200, RED_ICON, "image/png")
        if path == "/favicon.ico":
            return self.send(404, "no default favicon", "text/plain")
        if path in ("/report", "/raf", "/event"):
            return self.send(204, "", "text/plain")
        if path == "/tick" or path.startswith("/tick-"):
            return self.send(204, "", "text/plain")
        if path == "/redirect":
            return self.send(302, "", headers=[("Location", "/b.html")])
        if path.startswith("/slow-"):
            # /slow-<ms>.html: the response only starts after <ms> milliseconds.
            ms = int(path[len("/slow-"):].split(".")[0])
            time.sleep(ms / 1000)
            return self.send(200, page(f"Slow {ms}", "<p>slow</p>"))
        if path == "/reload-count.html":
            RELOAD_COUNT["n"] += 1
            return self.send(200, page(f"Served {RELOAD_COUNT['n']}"))
        if path == "/pushed-by-script":
            return self.send(200, page("Pushed (loaded directly)"))
        if path in PAGES and PAGES[path] is not None:
            return self.send(200, PAGES[path])
        return self.send(404, page("Not found"))


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


server = Server(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
