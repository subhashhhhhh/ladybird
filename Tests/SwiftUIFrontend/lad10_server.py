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
    "/ticker.html": page("Ticker", "<script>setInterval(() => fetch('/tick?' + Date.now()), 200)</script>"),
    "/reload-count.html": None,  # Built per request.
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
        if path in ("/report", "/raf"):
            return self.send(204, "", "text/plain")
        if path == "/tick":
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
