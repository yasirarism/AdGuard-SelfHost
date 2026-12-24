"""Halaman blokir untuk AdGuard Home. Hanya memakai pustaka standar Python.

Env: AGH_URL, AGH_USER, AGH_PASS, AGH_IP (opsional, IP tujuan koneksi),
     BRAND, CONTACT (opsional), LISTEN_PORT (default 8080)

PORT sengaja tidak dipakai, karena Easypanel mengisinya sendiri.
"""
import base64, html, http.client, json, os, re, ssl, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, urlsplit

URL = urlsplit(os.environ.get("AGH_URL", "http://127.0.0.1:3053"))
AUTH = "Basic " + base64.b64encode(
    f"{os.environ.get('AGH_USER', '')}:{os.environ.get('AGH_PASS', '')}".encode()).decode()
AGH_IP = os.environ.get("AGH_IP", "")
BRAND = os.environ.get("BRAND", "DNS Pribadi")
CONTACT = os.environ.get("CONTACT", "")
PAGE = Path(__file__).with_name("page.html").read_text(encoding="utf-8")
HOST_RE = re.compile(r"^(?=.{4,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$")

CATEGORIES = [  # (kata kunci di nama daftar, judul, penjelasan)
    (r"gambl|judi|casino|betting", "Perjudian", "Situs ini masuk daftar perjudian."),
    (r"porn|adult|nsfw|dewasa", "Konten dewasa", "Situs ini masuk daftar konten dewasa."),
    (r"malware|phish|threat|scam|fraud|malicious|badware", "Situs berbahaya",
     "Situs ini dilaporkan menyebarkan malware atau penipuan. Sebaiknya jangan dibuka."),
    (r"\bads?\b|adguard|adaway|tracker|tracking|oisd|hagezi|easylist|peter lowe",
     "Iklan atau pelacak", "Domain ini dipakai untuk iklan atau pelacakan."),
]

def _text(label, size):
    return (f'<text x="270" y="{226 + size * .36:.0f}" text-anchor="middle" font-size="{size}" '
            f'font-weight="800" fill="#14181a">{label}</text>')


# Warna latar dan gambar rambu untuk tiap kategori.
THEMES = {
    "Perjudian": ("#0d5440", '<rect x="251" y="207" width="38" height="38" rx="8" fill="#14181a"/>'
                  '<g fill="#fff"><circle cx="261" cy="217" r="4"/><circle cx="279" cy="217" r="4"/>'
                  '<circle cx="270" cy="226" r="4"/><circle cx="261" cy="235" r="4"/>'
                  '<circle cx="279" cy="235" r="4"/></g>'),
    "Konten dewasa": ("#5c2146", _text("18+", 28)),
    "Situs berbahaya": ("#981b1b", '<path d="M270 203l24 42h-48z" fill="#14181a" stroke="#14181a" '
                        'stroke-width="5" stroke-linejoin="round"/>'
                        '<path d="M270 217v13M270 237v1" stroke="#fff" stroke-width="5" stroke-linecap="round"/>'),
    "Iklan atau pelacak": ("#174a7c", _text("AD", 30)),
    "Layanan diblokir": ("#1f5663", '<path d="M256 209h10v34h-10zM274 209h10v34h-10z" fill="#14181a"/>'),
    "Diblokir pengelola": ("#7a4208", '<path d="M260 224v-7a10 10 0 0 1 20 0v7" fill="none" '
                           'stroke="#14181a" stroke-width="5"/>'
                           '<rect x="252" y="223" width="36" height="24" rx="4" fill="#14181a"/>'),
}
DEFAULT_THEME = ("#38433e", '<path d="M257 213l26 26M283 213l-26 26" stroke="#14181a" '
                 'stroke-width="8" stroke-linecap="round"/>')

_cache, _names, _lock = {}, {"at": 0, "map": {}}, threading.Lock()


class PinnedHTTPS(http.client.HTTPSConnection):
    """Terhubung ke AGH_IP, tetapi sertifikat tetap dicek terhadap nama domain."""
    def connect(self):
        import socket
        sock = socket.create_connection((AGH_IP or self.host, self.port), self.timeout)
        self.sock = ssl.create_default_context().wrap_socket(sock, server_hostname=self.host)


def agh(path):
    cls = PinnedHTTPS if URL.scheme == "https" else http.client.HTTPConnection
    con = cls(URL.hostname, URL.port, timeout=4)
    try:
        con.request("GET", "/control" + path, headers={"Authorization": AUTH})
        res = con.getresponse()
        body = res.read()
        if res.status != 200:
            raise OSError(f"AdGuard menjawab {res.status}")
        return json.loads(body)
    finally:
        con.close()


def list_names():
    if time.time() - _names["at"] > 300:
        lists = agh("/filtering/status").get("filters") or []
        _names.update(at=time.time(), map={f["id"]: f["name"] for f in lists})
    return _names["map"]


def is_block(item):
    reason, rules = item.get("reason", ""), item.get("rules") or []
    return (reason.startswith("Filtered") and reason != "FilteredSafeSearch") or (
        reason == "RewriteRule" and any("dnsrewrite" in r.get("text", "") for r in rules))


def lookup(host):
    """None kalau domain tidak diblokir, selain itu dict berisi alasannya."""
    item, via = agh("/filtering/check_host?name=" + quote(host)), ""
    if not is_block(item):
        # Blokir lewat CNAME hanya tercatat di Query Log.
        log = agh("/querylog?limit=20&search=" + quote(f'"{host}"')).get("data") or []
        item = next((e for e in log
                     if e.get("question", {}).get("name") == host and is_block(e)), None)
        if not item:
            return None
        via = next((a["value"].rstrip(".") for a in item.get("original_answer") or []
                    if a.get("type") == "CNAME"), "")
    reason = item["reason"]
    if reason == "FilteredSafeBrowsing":
        return dict(cat="Situs berbahaya", why=CATEGORIES[2][2], by="Safe Browsing", via=via)
    if reason == "FilteredParental":
        return dict(cat="Konten dewasa", why=CATEGORIES[1][2], by="Kontrol orang tua", via=via)
    if item.get("service_name"):
        return dict(cat="Layanan diblokir", why="Layanan ini dimatikan oleh pengelola.",
                    by=item["service_name"].capitalize(), via=via)
    fid = next((r.get("filter_list_id") for r in item.get("rules") or []), 0)
    name = list_names().get(fid, "")
    if not name:
        return dict(cat="Diblokir pengelola", why="Situs ini diblokir manual oleh pengelola.",
                    by="Aturan khusus", via=via)
    for pattern, cat, why in CATEGORIES:
        if re.search(pattern, name, re.I):
            return dict(cat=cat, why=why, by=name, via=via)
    return dict(cat="Diblokir", why="Situs ini ada di daftar blokir.", by=name, via=via)


def cached(host):
    with _lock:
        hit = _cache.get(host)
        if hit and hit[0] > time.time():
            return hit[1]
    result = lookup(host)
    with _lock:
        if len(_cache) > 5000:
            _cache.clear()
        _cache[host] = (time.time() + 60, result)
    return result


def render(host, info):
    e = html.escape
    via = f'<div><dt>Mengarah ke</dt><dd>{e(info["via"])}</dd></div>' if info["via"] else ""
    contact = f"<p class=help>Merasa ini keliru? Hubungi {e(CONTACT)}.</p>" if CONTACT else ""
    color, icon = THEMES.get(info["cat"], DEFAULT_THEME)
    values = {"COLOR": color, "ICON": icon, "HOST": e(host), "CAT": e(info["cat"]), "WHY": e(info["why"]),
              "BY": e(info["by"]), "VIA": via, "CONTACT": contact, "BRAND": e(BRAND)}
    return re.sub(r"\{\{(\w+)\}\}", lambda m: values[m[1]], PAGE)


class Handler(BaseHTTPRequestHandler):
    server_version, sys_version = "blockpage", ""
    timeout = 10

    def reply(self, code, body=b"", ctype="text/html; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Robots-Tag", "noindex")
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; style-src 'unsafe-inline'")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        if self.path == "/__health":
            return self.reply(200, b"ok", "text/plain")
        # Gambar, skrip, dan iframe iklan tidak perlu halaman.
        if self.headers.get("Sec-Fetch-Dest", "document") != "document":
            return self.reply(403)
        host = (self.headers.get("Host") or "").split(":")[0].rstrip(".").lower()
        if not HOST_RE.match(host):
            return self.reply(404, b"Tidak ditemukan", "text/plain")
        try:
            info = cached(host)
        except (OSError, ValueError, KeyError, http.client.HTTPException) as err:
            print("Gagal bertanya ke AdGuard:", err, flush=True)
            return self.reply(503, b"Halaman sedang tidak tersedia", "text/plain")
        if info is None:
            return self.reply(404, b"Tidak ditemukan", "text/plain")
        self.reply(403, render(host, info).encode())

    do_HEAD = do_GET

    def do_POST(self):
        self.close_connection = True
        self.reply(403)

    def log_message(self, *args):  # jangan mencatat situs yang dibuka pengguna
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("", int(os.environ.get("LISTEN_PORT", "8080"))), Handler).serve_forever()
