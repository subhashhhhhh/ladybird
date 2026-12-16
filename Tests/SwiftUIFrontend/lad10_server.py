#!/usr/bin/env python3
# TESTER-OWNED. Test pages for the LAD-10 suite, served on 127.0.0.1 only.
#
# Usage: lad10_server.py <port-file> <request-log>
# Writes the port it listens on to <port-file>, and one line per request ("<path>") to <request-log>.

import http.server
import socketserver
import struct
import os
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
BLUE_ICON = png(16, 16, (0, 0, 255, 255))
# Magenta, not green: a capture is in the display's colours, where plain green reads far from 0 255 0.
SITE_ICON = png(16, 16, (255, 0, 255, 255))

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

# /dialog.html?kind=alert|confirm|prompt&msg=<text>&def=<prompt default>&n=<dialogs in a row>&name=<tag>&auto=<ms>:
# titled "Dialog <name>"; asks on a click anywhere, or by itself <ms> after loading with auto. Each answer goes to
# /event?kind=answer&name=<name>&i=<which>&v=closed|true|false|null|str:<text>&ms=<how long it was up>.
DIALOG_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Dialog</title><style>
html, body { margin: 0; height: 100%; } #go { position: fixed; left: 0; top: 0; width: 100%; height: 100%; font-size: 40px; }
</style></head><body><button id=go>ask</button><script>
const p = new URLSearchParams(location.search);
const kind = p.get('kind') || 'alert', msg = p.has('msg') ? p.get('msg') : 'Hello', def = p.get('def') || '';
const n = +(p.get('n') || 1), name = p.get('name') || kind;
document.title = 'Dialog ' + name;
// NB: A synchronous request, so the report is out before a navigation the browser started can unload the page.
const send = o => { const x = new XMLHttpRequest(); x.open('GET', '/event?' + new URLSearchParams(Object.assign({ kind: 'answer', name }, o)), false); try { x.send(); } catch (e) {} };
function ask() {
    for (let i = 1; i <= n; i++) {
        const t0 = Date.now();
        let v;
        if (kind == 'alert') { alert(msg); v = 'closed'; }
        else if (kind == 'confirm') v = String(confirm(msg));
        else { const r = prompt(msg, def); v = r === null ? 'null' : 'str:' + r; }
        send({ i, v, ms: Date.now() - t0 });
    }
}
document.getElementById('go').onclick = ask;
if (p.has('auto')) setTimeout(ask, +(p.get('auto') || 100));
</script></body></html>"""

REPORT_INPUTS = """<script>
for (const e of document.querySelectorAll('input, select'))
    for (const type of ['input', 'change', 'cancel'])
        e.addEventListener(type, () => fetch('/event?' + new URLSearchParams({ kind: type, id: e.id,
            v: e.type == 'file' ? [...e.files].map(f => f.name).join('|') : e.value, n: e.files ? e.files.length : 0 })));
</script>"""

# /select.html: #top (20,20, 200 wide) with groups, a disabled option and Apple selected; #wide (20,80) asks for 4000 px;
# #low sits at the bottom edge with 40 items.
SELECT_PAGE = ("""<!DOCTYPE html><html><head><meta charset=utf-8><title>Select</title><style>
html, body { margin: 0; height: 100%; } select { position: fixed; font-size: 16px; height: 30px; }
</style></head><body>
<select id=top style="left:20px;top:20px;width:200px"><optgroup label="Fruit"><option value=apple>Apple</option>
<option value=banana disabled>Banana</option><option value=cherry>Cherry</option></optgroup>
<optgroup label="Veg"><option value=daikon>Daikon</option></optgroup></select>
<select id=wide style="left:20px;top:80px;width:4000px"><option value=w1>Wide one</option><option value=w2>Wide two</option></select>
<select id=low style="left:20px;bottom:4px;width:200px">"""
               + "".join(f"<option value=i{i}>Item {i}</option>" for i in range(1, 41))
               + "</select>" + REPORT_INPUTS + """<script>
// /select.html?remove takes #top out of the page 1.5 s after it is pressed; ?grow adds the option Eggplant to it then.
const mode = location.search.slice(1), first = document.getElementById('top');
if (mode) {
    document.title = 'Select ' + mode;
    first.addEventListener('mousedown', () => setTimeout(() => {
        if (mode == 'remove') first.remove();
        if (mode == 'grow') first.querySelector('optgroup[label=Veg]').append(new Option('Eggplant', 'eggplant'));
    }, 1500), { once: true });
}
</script></body></html>""")

# /date.html: one input of each kind, 50 px apart from (20,20), each 200x30, with values; #d has min and max.
DATE_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Dates</title><style>
html, body { margin: 0; } input { position: fixed; left: 20px; width: 200px; height: 30px; font-size: 16px; }
</style></head><body>
<input id=d type=date value=2026-12-08 min=2026-01-01 max=2026-12-31 style="top:20px">
<input id=t type=time value=13:45 style="top:70px">
<input id=dt type=datetime-local value=2026-12-08T13:45 style="top:120px">
<input id=m type=month value=2026-12 style="top:170px">
<input id=w type=week value=2026-W50 style="top:220px">
""" + REPORT_INPUTS + "</body></html>"

# /file.html: #f (20,20), #fm multiple (20,80), #fa accepting PNG only (20,140); each 300x40.
FILE_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Files</title><style>
html, body { margin: 0; } input { position: fixed; left: 20px; width: 300px; height: 40px; }
</style></head><body>
<input id=f type=file style="top:20px"><input id=fm type=file multiple style="top:80px">
<input id=fa type=file accept=".png,image/png" style="top:140px">
""" + REPORT_INPUTS + "</body></html>"

# /color.html: #c (20,20, 100x40), green to start.
COLOR_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Color</title><style>
html, body { margin: 0; } input { position: fixed; left: 20px; top: 20px; width: 100px; height: 40px; }
</style></head><body><input id=c type=color value=#00ff00>
""" + REPORT_INPUTS + "</body></html>"


# LAD-37 /ime.html: #i, a text input (20,20, 400x30), and #ta, a textarea (20,80, 400x120), both focused by a click. Every
# keydown, composition event and input event goes to /event?kind=<type>&id=<element>&v=<value>&d=<data>&k=<key>&c=<isComposing>.
IME_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>IME</title><style>
html, body { margin: 0; } input, textarea { position: fixed; left: 20px; width: 400px; font: 18px sans-serif; }
</style></head><body><input id=i style="top:20px;height:30px" spellcheck=true>
<textarea id=ta style="top:80px;height:120px" spellcheck=true></textarea><script>
for (const e of document.querySelectorAll('input, textarea'))
    for (const type of ['keydown', 'compositionstart', 'compositionupdate', 'compositionend', 'input'])
        e.addEventListener(type, ev => fetch('/event?' + new URLSearchParams({ kind: type, id: e.id, v: e.value,
            d: ev.data ?? '', k: ev.key ?? '', c: ev.isComposing ? 1 : 0 })));
</script></body></html>"""

# /find.html: words to find, a field that reports keys, and a word far down (finding it scrolls). ?sel selects "banana".
FIND_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Find</title><style>
html, body { margin: 0; font: 18px sans-serif; } input { position: fixed; left: 20px; top: 20px; width: 300px; height: 30px; }
</style></head><body><input id=i><p id=t style="margin: 80px 20px 0">apple banana Apple cherry apple</p>
<p id=far style="margin: 3000px 20px 40px">kiwi</p><script>
const i = document.getElementById('i');
for (const type of ['keydown', 'input'])
    i.addEventListener(type, ev => fetch('/event?' + new URLSearchParams({ kind: type, id: 'i', v: i.value, k: ev.key ?? '' })));
let last = -1;
addEventListener('scroll', () => { const y = Math.round(scrollY); if (Math.abs(y - last) > 50) { last = y; fetch('/event?kind=scroll&id=w&v=' + y); } });
if (location.search.includes('sel')) {
    const t = document.getElementById('t').firstChild, r = document.createRange();
    r.setStart(t, 6); r.setEnd(t, 12); getSelection().removeAllRanges(); getSelection().addRange(r);
}
</script></body></html>"""

# /context.html: one thing of each kind at a fixed place (CSS px), for right-click menus. ?sel selects "selectable".
CONTEXT_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Context</title><style>
html, body { margin: 0; font: 18px sans-serif; } .f { position: fixed; left: 20px; margin: 0; }
</style></head><body>
<p class=f id=t style="top:20px">selectable words here</p>
<a class=f id=l style="top:60px" href="/b.html">a link</a>
<a class=f id=m style="top:100px" href="mailto:someone@example.com">mail</a>
<a class=f id=p style="top:140px" href="tel:+15550100">phone</a>
<img class=f id=img style="top:180px" src="/red.png" width=40 height=40>
<a class=f id=limg style="top:180px; left:100px" href="/c.html"><img src="/red.png" width=40 height=40></a>
<input class=f id=i style="top:240px; width:300px; height:30px; font:18px sans-serif" value="teh word" spellcheck=true>
<script>
const i = document.getElementById('i');
i.addEventListener('input', () => fetch('/event?' + new URLSearchParams({ kind: 'input', id: 'i', v: i.value })));
document.addEventListener('selectionchange', () => fetch('/event?' + new URLSearchParams({ kind: 'selection', id: 'doc', v: String(getSelection()) })));
if (location.search.includes('sel')) {
    const t = document.getElementById('t').firstChild, r = document.createRange();
    r.setStart(t, 0); r.setEnd(t, 10); getSelection().removeAllRanges(); getSelection().addRange(r);
}
</script></body></html>"""

# /perm.html?kind=geo,notify,camera,mic: asks for each, in order, and reports /event?kind=perm&id=<kind>&v=<result>.
PERM_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Permissions</title></head><body><p>perm</p><script>
const report = (id, v) => fetch('/event?' + new URLSearchParams({ kind: 'perm', id, v: String(v) }));
const ask = {
    geo: () => new Promise(done => navigator.geolocation.getCurrentPosition(() => done('ok'), e => done('error ' + e.code))),
    notify: () => Notification.requestPermission(),
    camera: () => navigator.mediaDevices.getUserMedia({ video: true }).then(() => 'ok', e => e.name),
    mic: () => navigator.mediaDevices.getUserMedia({ audio: true }).then(() => 'ok', e => e.name),
};
// ?onclick=<kind>: asks on a click anywhere (notifications need the user's activation).
const onclickKind = new URLSearchParams(location.search).get('onclick');
if (onclickKind) addEventListener('click', async () => { try { report(onclickKind, await ask[onclickKind]()); } catch (e) { report(onclickKind, 'threw ' + e.name); } });
(async () => {
    for (const kind of (new URLSearchParams(location.search).get('kind') || '').split(',').filter(Boolean)) {
        try { report(kind, await ask[kind]()); } catch (e) { report(kind, 'threw ' + e.name); }
    }
})();
</script></body></html>"""

# /fs.html?do=fullscreen|lock: a click asks for that; reports fullscreenchange, pointerlockchange, their errors, and the
# movement while locked (/event?kind=fs&id=<what>&v=<state>).
FS_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Exclusive</title>
<style>html, body { margin: 0; height: 100%; background: #eef; }</style></head><body><script>
const report = (id, v) => fetch('/event?' + new URLSearchParams({ kind: 'fs', id, v: String(v) }));
const what = new URLSearchParams(location.search).get('do');
addEventListener('click', () => {
    if (what === 'fullscreen') document.documentElement.requestFullscreen().then(() => report('request', 'ok'), e => report('request', e.name));
    if (what === 'lock') document.body.requestPointerLock();
});
document.addEventListener('fullscreenchange', () => report('fullscreen', document.fullscreenElement ? 'on' : 'off'));
document.addEventListener('fullscreenerror', () => report('fullscreen', 'error'));
document.addEventListener('pointerlockchange', () => report('lock', document.pointerLockElement ? 'on' : 'off'));
document.addEventListener('pointerlockerror', () => report('lock', 'error'));
let dx = 0;
addEventListener('mousemove', e => { if (document.pointerLockElement) { dx += e.movementX; report('move', dx); } });
</script></body></html>"""

# /video.html: a looping muted video; a click asks for picture-in-picture (or leaves it); reports the PiP events.
VIDEO_PAGE = """<!DOCTYPE html><html><head><meta charset=utf-8><title>Video</title></head><body style="margin:0">
<video id=v src="/media/v.webm" width=320 height=180 muted loop autoplay></video><script>
const v = document.getElementById('v'), report = (id, val) => fetch('/event?' + new URLSearchParams({ kind: 'pip', id, v: String(val) }));
v.addEventListener('enterpictureinpicture', () => report('state', 'in'));
v.addEventListener('leavepictureinpicture', () => report('state', 'out'));
v.addEventListener('playing', () => report('video', 'playing'));
v.addEventListener('pause', () => report('video', 'paused'));
v.addEventListener('volumechange', () => report('video', v.muted ? 'muted' : 'unmuted'));
v.addEventListener('ratechange', () => report('video', 'rate ' + v.playbackRate));
addEventListener('click', e => {
    if (e.clientY < 200) return;
    (document.pictureInPictureElement ? document.exitPictureInPicture() : v.requestPictureInPicture())
        .then(() => report('request', 'ok'), err => report('request', err.name));
});
</script></body></html>"""

# /a11y.html: one of each kind of node, for the page's accessibility tree; the button reports its click and renames
# itself; text appears after a second; hidden content must not show.
A11Y_PAGE = """<!DOCTYPE html><html lang=en><head><meta charset=utf-8><title>Accessible</title></head><body>
<h1>Hello heading</h1><p>Some text here.</p><a href="/b.html">A link</a>
<button id=b onclick="this.textContent = 'Done'; fetch('/event?kind=click&id=b&v=1'); document.getElementById('live').textContent = 'Saved now'">Press me</button>
<input aria-label="Name field"><label><input type=checkbox> Agree</label>
<label><input type=checkbox switch onchange="fetch('/event?kind=switch&id=s&v=' + this.checked)"> Dark switch</label>
<img src="/red.png" alt="Red square" width=20 height=20>
<ul><li>First item</li><li>Second item</li></ul>
<div style="display:none">Hidden by CSS</div><div aria-hidden="true">Hidden by ARIA</div>
<div id=live aria-live="polite"></div><div id=later></div>
<script>setTimeout(() => { document.getElementById('later').textContent = 'Added later'; }, 1000)</script>
</body></html>"""

PAGES = {
    # A page whose script reports each load (to tell whether scripting runs).
    "/js.html": page("Script", "<p>js</p>", "<script>fetch('/event?kind=js&id=load&v=' + Date.now())</script>"),
    "/a11y.html": A11Y_PAGE,
    # A textarea with text in it, and one that can't be changed. The title says: input events heard | which has the
    # keyboard | the first one's text | the second one's text.
    "/textarea.html": page("0|none|old text|fixed", "<textarea id=ta aria-label=Notes>old text</textarea><textarea id=ro readonly aria-label=Fixed>fixed</textarea>"
                           "<script>let n = 0; const ta = document.getElementById('ta'), ro = document.getElementById('ro');"
                           "const say = () => { const a = document.activeElement; document.title = [n, a && a.id ? a.id : 'none', ta.value, ro.value].join('|'); };"
                           "document.addEventListener('input', () => { n++; say(); }); document.addEventListener('focusin', say);</script>"),
    # LAD-62: asks to read the clipboard when its button is pressed (twice with ?twice) and says how each request ended. It never shows or reports
    # what it read: the clipboard may hold the user's things.
    "/paste.html": page("Paste asking", "<button id=ask style='font-size:30px'>Ask to paste</button>", "<script>"
                        "function ask(n) { return navigator.clipboard.readText().then(() => n + ':read', e => n + ':' + e.name); }"
                        "addEventListener('DOMContentLoaded', () => document.getElementById('ask').onclick = () => {"
                        " const twice = location.search.includes('twice'); document.title = 'Paste waiting';"
                        " const r = []; const show = () => { document.title = 'Paste ' + r.filter(Boolean).join(' '); };"
                        " (twice ? [1, 2] : [1]).forEach(n => ask(n).then(v => { r[n - 1] = v; show(); })); });"
                        "</script>"),
    # LAD-62: a big link to hover, and one to a long address.
    "/links.html": page("Links", "<a id=t href='/w/hover-target.html' style='display:block;font-size:80px;padding:40px'>Target</a>"
                        "<a href='/w/" + "long" * 60 + ".html' style='display:block;font-size:40px;padding:20px'>Long</a>"),
    # A French page and an English one, for translation.
    "/fr.html": '<!DOCTYPE html><html lang="fr"><head><meta charset=utf-8><title>Page en français</title></head><body><p>Bonjour tout le monde. Ceci est une page écrite en français, avec plusieurs phrases pour que la langue soit claire.</p></body></html>',
    "/en.html": '<!DOCTYPE html><html lang="en"><head><meta charset=utf-8><title>English page</title></head><body><p>Hello everyone. This page is written in English, with a few sentences so the language is clear.</p></body></html>',
    # A page that sends itself to another app's scheme at load, without a click (the engine must refuse).
    "/ext.html": page("External", "<p>ext</p>", "<script>setTimeout(() => { location.href = 'facetime:someone@example.invalid'; }, 300)</script>"),
    "/video.html": VIDEO_PAGE,
    "/fs.html": FS_PAGE,
    "/perm.html": PERM_PAGE,
    # /passkey.html: buttons that call navigator.credentials.create() and get() for this host, and report how each
    # ended, as kind=passkey&op=<create|get>&r=<ok|error name>.
    # A page that sets two globals the way an ad script would, then reports what reads back (for LAD-25's scriptlets):
    # kind=scriptlet&host=<host>&ad=<adTimer>&trusted=<trustedValue>, and a title "adTimer=<n>".
    "/scriptlet.html": page("Scriptlet page", "<p>scriptlet</p>",
        "<script>window.adTimer = 30; window.trustedValue = 1;"
        "document.title = 'adTimer=' + window.adTimer;"
        "fetch('/event?kind=scriptlet&host=' + location.hostname + '&ad=' + window.adTimer + '&trusted=' + window.trustedValue);</script>"),
    "/passkey.html": page("Passkeys",
        "<button id=create onclick=mk()>Create passkey</button> <button id=get onclick=gt()>Use passkey</button>",
        "<script>const rep = (op, r) => fetch('/event?kind=passkey&op=' + op + '&r=' + encodeURIComponent(r));"
        "const ch = () => crypto.getRandomValues(new Uint8Array(32));"
        "function mk() { navigator.credentials.create({ publicKey: { challenge: ch(), rp: { name: 'Test site', id: location.hostname },"
        " user: { id: new Uint8Array([1, 2, 3, 4]), name: 'tester@example.test', displayName: 'Tester' },"
        " pubKeyCredParams: [{ type: 'public-key', alg: -7 }], authenticatorSelection: { userVerification: 'required' }, timeout: 60000 } })"
        ".then(() => rep('create', 'ok'), e => rep('create', e.name)); }"
        "function gt() { navigator.credentials.get({ publicKey: { challenge: ch(), rpId: location.hostname, userVerification: 'required', timeout: 60000 } })"
        ".then(() => rep('get', 'ok'), e => rep('get', e.name)); }</script>"),
    "/context.html": CONTEXT_PAGE,
    "/find.html": FIND_PAGE,
    "/a.html": page("Page A", "<p>A</p>"),
    "/b.html": page("Page B", "<p>B</p>"),
    "/c.html": page("Page C", "<p>C</p>"),
    "/unicode.html": page(UNICODE_TITLE, "<p>unicode</p>"),
    "/untitled.html": "<!DOCTYPE html><p>no title</p>",
    "/favicon.html": page("With favicon", "<p>icon</p>", "<link rel=icon href=/red.png>"),
    "/no-favicon.html": page("Without favicon", "<p>no icon</p>"),
    "/favicon-blue.html": page("With blue favicon", "<p>blue icon</p>", "<link rel=icon href=/blue.png>"),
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
    # A link that opens /w/kilo.html in a new tab (a tab opened from this one).
    "/new-tab-opener.html": page("New tab opener", "<a href=/w/kilo.html target=_blank style='font-size:40px'>Open Kilo</a>"),
    "/popup-opener.html": page("Opener", "<button id=open style='position:fixed;left:0;top:0;width:100%;height:50%' "
                               "onclick=\"fetch('/event?kind=popup&ok=' + !!window.open('/paint.html', 'pop', 'popup,width=420,height=320,left=200,top=150'))\">open</button>"
                               "<a id=blank href=/b.html target=_blank style='position:fixed;left:0;top:60%;font-size:40px'>blank</a>"),
    # /store.html?<value>: stores the value in a cookie and in localStorage, then reports what it stored. /peek.html?<who>
    # reports the cookie and localStorage it can see, as kind=peek&who=<who>&c=<cookie>&ls=<localStorage>.
    # LAD-26 containers. /c/set.html?<v>: stores <v> as a cookie, in localStorage, in IndexedDB and in Cache Storage,
    # then reports kind=cset&v=<v>. /c/get.html?<who>: reports what it can see of each, as kind=cget&who=<who>&cookie=
    # &ls=&idb=&cache= (empty for none). /c/bc-listen.html?<who> reports BroadcastChannel "lad26" messages as
    # kind=bc&who=<who>&msg=; /c/bc-send.html?<msg> sends one. /c/uses-cache.html loads /c/cached.js. /c/popup.html?<who>
    # opens /c/get.html?<who> on 127.0.0.1 as a pop-up from a click (its button is "Open pop-up").
    "/c/set.html": page("Container set", "<p>set</p>",
        "<script>(async () => { const v = decodeURIComponent(location.search.slice(1));"
        "document.cookie = 'ck=' + v + '; max-age=3600; path=/'; localStorage.setItem('ls', v);"
        "await new Promise(r => { const q = indexedDB.open('lad26', 1); q.onupgradeneeded = () => q.result.createObjectStore('s');"
        " q.onsuccess = () => { const t = q.result.transaction('s', 'readwrite'); t.objectStore('s').put(v, 'k'); t.oncomplete = r; t.onerror = r; }; q.onerror = r; });"
        "try { const c = await caches.open('lad26'); await c.put('/c/key', new Response(v)); } catch (e) {}"
        "fetch('/event?kind=cset&v=' + encodeURIComponent(v)); document.title = 'Set ' + v; })();</script>"),
    "/c/get.html": page("Container get", "<p>get</p>",
        "<script>(async () => { const who = decodeURIComponent(location.search.slice(1));"
        "const ck = (document.cookie.match(/(?:^|; )ck=([^;]*)/) || ['', ''])[1]; const ls = localStorage.getItem('ls') || '';"
        "const idb = await new Promise(r => { const q = indexedDB.open('lad26', 1); q.onupgradeneeded = () => q.result.createObjectStore('s');"
        " q.onsuccess = () => { try { const g = q.result.transaction('s').objectStore('s').get('k'); g.onsuccess = () => r(g.result || ''); g.onerror = () => r(''); } catch (e) { r(''); } }; q.onerror = () => r(''); });"
        "let cache = ''; try { const c = await caches.open('lad26'); const m = await c.match('/c/key'); cache = m ? await m.text() : ''; } catch (e) {}"
        "fetch('/event?kind=cget&who=' + encodeURIComponent(who) + '&cookie=' + encodeURIComponent(ck) + '&ls=' + encodeURIComponent(ls)"
        " + '&idb=' + encodeURIComponent(idb) + '&cache=' + encodeURIComponent(cache)); document.title = 'Got ' + who; })();</script>"),
    "/c/bc-listen.html": page("Listening", "<p>listen</p>",
        "<script>const who = location.search.slice(1); const bc = new BroadcastChannel('lad26');"
        "bc.onmessage = e => fetch('/event?kind=bc&who=' + who + '&msg=' + encodeURIComponent(e.data));"
        "fetch('/event?kind=bclisten&who=' + who);</script>"),
    "/c/bc-send.html": page("Sending", "<p>send</p>",
        "<script>const bc = new BroadcastChannel('lad26'); bc.postMessage(location.search.slice(1)); fetch('/event?kind=bcsent');</script>"),
    "/c/uses-cache.html": page("Uses cache", "<p>cache</p>", "<script src=/c/cached.js></script>"),
    "/c/popup.html": page("Pop-up opener", "<button onclick=\"window.open('http://127.0.0.1:' + location.port + '/c/get.html?' + location.search.slice(1), '_blank', 'popup,width=400,height=300')\">Open pop-up</button>"),
    # /sess.html?<v>: sets a session cookie s=<v> (no expiry) if <v> isn't "check", then reports what it sees as
    # kind=sess&v=<v>&c=<document.cookie>.
    "/sess.html": page("Session", "<script>const v = location.search.slice(1); if (v !== 'check') document.cookie = 's=' + v + '; path=/';"
                                  "fetch('/event?kind=sess&v=' + v + '&c=' + encodeURIComponent(document.cookie)); document.title = 'Session ' + v;</script>"),
    # LAD-56 passwords. The forms never carry real data; POST bodies are read and dropped, never logged.
    # /login.html POSTs to /welcome.html (no password field there: success). /login-fail.html POSTs to itself (the
    # password field comes back: failure). /spa-login.html signs in by fetch and removes the form. /auto-login.html
    # fills and submits itself on load (no user gesture). /frame-login.html frames /login.html from the other host
    # (127.0.0.1 <-> localhost). /two-fields.html is a change-password form.
    "/login.html": page("Login", "<form id=f method=post action=/welcome.html>"
                                 "<input id=user name=user type=email autocomplete=username aria-label=Email>"
                                 "<input id=pass type=password name=pass aria-label=Password><button id=go type=submit>Sign in</button></form>"
                                 "<script>document.getElementById('f').addEventListener('submit', () => fetch('/event?kind=submit&page=login'));"
                                 "for (const id of ['user', 'pass']) document.getElementById(id).addEventListener('input', e => fetch('/event?kind=pwinput&id=' + id + '&len=' + e.target.value.length));</script>"),
    "/welcome.html": page("Welcome", "<p>Signed in.</p>"),
    "/login-fail.html": page("Login failed", "<p>Wrong password.</p><form method=post action=/login-fail.html>"
                                 "<input name=user type=email autocomplete=username aria-label=Email><input type=password name=pass aria-label=Password>"
                                 "<button type=submit>Sign in</button></form>"),
    "/spa-login.html": page("SPA login", "<form id=f><input name=user type=email autocomplete=username aria-label=Email>"
                                 "<input type=password name=pass aria-label=Password><button type=submit>Sign in</button></form>"
                                 "<script>document.getElementById('f').addEventListener('submit', async e => { e.preventDefault();"
                                 " await fetch('/ok'); document.getElementById('f').remove(); document.title = 'SPA signed in'; });</script>"),
    "/auto-login.html": page("Auto login", "<form id=f method=post action=/welcome.html><input name=user type=email autocomplete=username>"
                                 "<input type=password name=pass aria-label=Password><button type=submit>Sign in</button></form>"
                                 "<script>const f = document.getElementById('f'); f.user.value = 'auto@example.com'; f.pass.value = 'auto-secret-1';"
                                 " f.requestSubmit();</script>"),
    "/frame-login.html": page("Framed login", "<iframe id=fr width=600 height=300></iframe>"
                                 "<script>const h = location.hostname === '127.0.0.1' ? 'localhost' : '127.0.0.1';"
                                 " document.getElementById('fr').src = 'http://' + h + ':' + location.port + '/login.html';</script>"),
    "/two-fields.html": page("Change password", "<form method=post action=/welcome.html><input name=user type=email autocomplete=username>"
                                 "<input type=password name=current autocomplete=current-password>"
                                 "<input type=password name=new autocomplete=new-password><button type=submit>Change</button></form>"),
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
    # LAD-34. Every page reports what it gets to /event (kind=answer|input|change|cancel), so the request log holds it.
    "/dialog.html": DIALOG_PAGE,
    "/select.html": SELECT_PAGE,
    # A text field with suggestions of its own (<datalist>). The title says what it holds.
    "/datalist.html": page("datalist []", "<input id=f list=l style='position:fixed;left:20px;top:20px;width:200px;height:30px;font-size:16px'>"
                           "<datalist id=l><option value=apple><option value=apricot><option value=banana></datalist>"
                           "<script>document.getElementById('f').addEventListener('input', e => { document.title = 'datalist [' + e.target.value + ']'; });</script>"),
    "/date.html": DATE_PAGE,
    "/file.html": FILE_PAGE,
    "/color.html": COLOR_PAGE,
    "/ime.html": IME_PAGE,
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
        if path == "/blue.png":
            return self.send(200, BLUE_ICON, "image/png")
        if path == "/favicon.ico":
            # Only the localhost name has a site icon (a magenta square), for lad_favicons' stand-in cases; 127.0.0.1 has
            # none, which the tab suite relies on.
            if self.headers.get("Host", "").startswith("localhost"):
                return self.send(200, SITE_ICON, "image/png")
            return self.send(404, "no default favicon", "text/plain")
        if path in ("/report", "/raf", "/event", "/ok"):
            return self.send(204, "", "text/plain")
        if path == "/tick" or path.startswith("/tick-"):
            return self.send(204, "", "text/plain")
        if path == "/c/cached.js":
            # Cacheable for an hour, with an ETag: a second load in the same session must not reach the server.
            if self.headers.get("If-None-Match") == '"lad26"':
                self.send_response(304); self.send_header("ETag", '"lad26"'); self.send_header("Content-Length", "0"); self.end_headers(); return
            data = b"window.cachedLoaded = true;"
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "max-age=3600")
            self.send_header("ETag", '"lad26"')
            self.end_headers()
            self.wfile.write(data)
            return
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
        if path.startswith("/w/late-") and path.endswith(".html"):
            # /w/late-<name>.html: titled "Early", then "<Name> late" 300 ms after loading (a title change).
            name = path[len("/w/late-"):-len(".html")]
            return self.send(200, page("Early", "<p>late</p>", f"<script>setTimeout(() => document.title = '{name.capitalize()} late', 300)</script>"))
        if path.startswith("/w/") and path.endswith(".html"):
            # /w/<name>.html: a page titled "<Name> page", for history and suggestions.
            name = path[len("/w/"):-len(".html")]
            return self.send(200, page(f"{name.capitalize()} page", f"<p>{name}</p>"))
        if path.startswith("/made-data/") or path.startswith("/made-blob/"):
            # /made-data/<name>, /made-blob/<name>: a page that makes a file itself and downloads it as <name>, from a
            # data: address or from a blob: one, half a second after loading. The file's text is "made by the page".
            kind, name = path[1:].split("/", 1)
            if kind == "made-data":
                script = "a.href = 'data:text/plain,made by the page';"
            else:
                script = "a.href = URL.createObjectURL(new Blob(['made by the page'], { type: 'text/plain' }));"
            return self.send(200, page("Made " + kind[5:], "<p><a id=a download>the file</a></p>",
                f"<script>addEventListener('load', () => setTimeout(() => {{ const a = document.getElementById('a'); a.download = {name!r}; {script} a.click(); document.title += ' asked'; }}, 500))</script>"))
        if path.startswith("/dl/") or path.startswith("/dl-slow/"):
            # /dl/<name>: 200,000 bytes to download. /dl-slow/<name>: the same, sent over about 4 seconds.
            body = bytes(i % 251 for i in range(200_000))
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            step = 10_000 if path.startswith("/dl-slow/") else len(body)
            try:
                for i in range(0, len(body), step):
                    self.wfile.write(body[i:i + step]); self.wfile.flush()
                    if step != len(body): time.sleep(0.2)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if path.startswith("/media/") and os.environ.get("LAD_MEDIA_DIR"):
            # /media/<name>: a file from $LAD_MEDIA_DIR (a suite makes its media there).
            name = os.path.basename(path)
            full = os.path.join(os.environ["LAD_MEDIA_DIR"], name)
            if os.path.isfile(full):
                with open(full, "rb") as f:
                    return self.send(200, f.read(), "video/webm" if name.endswith(".webm") else "application/octet-stream")
        if path == "/pushed-by-script":
            return self.send(200, page("Pushed (loaded directly)"))
        if path in PAGES and PAGES[path] is not None:
            return self.send(200, PAGES[path])
        return self.send(404, page("Not found"))

    def do_POST(self):
        path = self.path.split("?")[0]
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(length)  # dropped: test passwords never reach the log
        with open(sys.argv[2], "a") as log:
            log.write("POST " + self.path + "\n")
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
