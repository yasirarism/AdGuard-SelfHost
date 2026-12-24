#!/usr/bin/env python3
"""Mengarahkan domain tak dikenal di Traefik (Easypanel) ke halaman blokir.

Pakai : sudo python3 pasang-blockpage.py NAMA_SERVICE
Hapus : sudo python3 pasang-blockpage.py --hapus
main.yaml milik Easypanel hanya dibaca. Perubahan ada di custom.yaml saja dan
dibatalkan otomatis kalau tes gagal atau aplikasi lain terganggu.
"""
import json, os, re, subprocess, sys, time
from pathlib import Path

DIR = Path(os.environ.get("TRAEFIK_DIR", "/etc/easypanel/traefik/config"))
HTTP, HTTPS = os.environ.get("HTTP_PORT", "80"), os.environ.get("HTTPS_PORT", "443")
MAIN, CUSTOM = DIR / "main.yaml", DIR / "custom.yaml"
MARK = "# dibuat oleh pasang-blockpage.py"
TEST = "doubleclick.net"  # hampir selalu ada di daftar blokir iklan


def die(msg):
    sys.exit(f"[x] {msg}")


def fetch(host, https=True):
    """(kode status, isi) dari Traefik lokal."""
    scheme, port = ("https", HTTPS) if https else ("http", HTTP)
    out = subprocess.run(
        ["curl", "-sk", "--noproxy", "*", "-m", "10", "-w", "\n%{http_code}",
         "--resolve", f"{host}:{port}:127.0.0.1", f"{scheme}://{host}:{port}/"],
        capture_output=True, text=True, errors="replace").stdout
    body, _, code = out.rpartition("\n")
    return code, body


def is_page(result):
    return result[0] == "403" and f"<title>{TEST} diblokir</title>" in result[1]


def remove():
    if CUSTOM.exists():
        if not CUSTOM.read_text().startswith(MARK):
            die(f"{CUSTOM} bukan buatan skrip ini, tidak dihapus.")
        CUSTOM.unlink()


def main():
    if os.geteuid() != 0:
        die("Jalankan dengan sudo.")
    if len(sys.argv) != 2:
        die("Pakai: sudo python3 pasang-blockpage.py NAMA_SERVICE")
    if sys.argv[1] == "--hapus":
        remove()
        return print("Halaman blokir dilepas dari Traefik.")
    service = sys.argv[1]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", service):
        die("Nama service tidak valid.")
    if CUSTOM.exists() and not CUSTOM.read_text().startswith(MARK):
        die(f"{CUSTOM} sudah ada dan bukan buatan skrip ini. Tidak ada yang diubah.")
    try:
        routers = json.loads(MAIN.read_text())["http"]["routers"]
    except (OSError, ValueError, KeyError) as err:
        die(f"Tidak bisa membaca {MAIN}: {err}")

    entry = {True: set(), False: set()}
    hosts = set()
    for r in routers.values():
        entry["tls" in r].update(r.get("entryPoints") or [])
        hosts.update(re.findall(r"Host\(`([A-Za-z0-9.-]+)`\)", r.get("rule", "")))
    secure = sorted(entry[True])
    plain = sorted(entry[False] - entry[True])
    if not secure or not plain:
        die(f"Entrypoint tidak dikenali: https={secure} http={plain}")
    print(f"Entrypoint: http={plain} https={secure}, aplikasi: {len(hosts)} domain")

    print("==> Mencatat kondisi aplikasi sebelum diubah")
    before = {h: fetch(h)[0] for h in sorted(hosts)}

    # Prioritas 2: selalu kalah dari aturan domain aplikasi (prioritas = panjang aturan).
    route = {"rule": "PathPrefix(`/`)", "priority": 2, "service": "blockpage-fallback"}
    config = {"http": {
        "routers": {
            "blockpage-http": {**route, "entryPoints": plain},
            "blockpage-https": {**route, "entryPoints": secure, "tls": {}}},
        "services": {"blockpage-fallback": {"loadBalancer": {
            "servers": [{"url": f"http://{service}:8080"}]}}}}}
    old = CUSTOM.read_text() if CUSTOM.exists() else None
    CUSTOM.write_text(f"{MARK}\n{json.dumps(config, indent=2)}\n")
    CUSTOM.chmod(0o644)

    print("==> Mengetes halaman blokir")
    result = {}
    for _ in range(10):
        time.sleep(2)
        result = {"https": fetch(TEST), "http": fetch(TEST, False)}
        if all(is_page(r) for r in result.values()):
            break
        if result["https"][0] == "503":  # jangan memicu kunci login AdGuard
            break

    def rollback(msg):
        CUSTOM.unlink() if old is None else CUSTOM.write_text(old)
        die(msg + "\n    Perubahan sudah dibatalkan.")

    changed = []
    for h, code in before.items():
        now = fetch(h)[0]
        if now != code:
            time.sleep(3)
            now = fetch(h)[0]
        if now != code:
            changed.append(f"{h}: {code} -> {now}")
    if changed:
        rollback("Respons aplikasi berubah:\n    " + "\n    ".join(changed))
    if not is_page(result["https"]):
        code, body = result["https"]
        hint = {"503": "Halaman blokir tidak bisa menghubungi AdGuard. Cek AGH_URL, AGH_USER, AGH_PASS.\n"
                       "    Setelah 5 kali password salah, AdGuard mengunci login 15 menit.",
                "502": "Traefik tidak bisa menghubungi aplikasi. Cek nama service dan port 8080.",
                "404": f"Traefik belum membaca custom.yaml, atau {TEST} tidak diblokir AdGuard.",
                }.get(code, "Respons tidak dikenali.")
        rollback(f"Halaman blokir belum muncul (kode {code}: {body[:80]!r}).\n    {hint}")
    if not is_page(result["http"]):
        print(f"[!] Lewat HTTP belum muncul (kode {result['http'][0]}), HTTPS sudah.")
    print("SELESAI. Halaman blokir aktif di Traefik, aplikasi lain tidak berubah.")


main()
