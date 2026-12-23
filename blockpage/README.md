# Halaman blokir

Halaman yang muncul saat pengguna membuka domain yang diblokir AdGuard Home. Nama domain, kategori, dan daftar pemblokirnya diambil otomatis dari API AdGuard Home. Hanya memakai pustaka standar Python.

> **Status: eksperimental.** Aplikasinya sudah dites dengan AdGuard Home, tetapi pemasangan bersama Traefik/Easypanel belum.

## Environment

| Variabel | Isi |
|---|---|
| `AGH_URL` | Alamat AdGuard Home, misalnya `https://dns.example.com:8443` |
| `AGH_USER`, `AGH_PASS` | Akun admin AdGuard Home. Jangan di-commit |
| `AGH_IP` | Opsional. IP tujuan koneksi kalau berbeda dari hasil DNS |
| `BRAND` | Opsional. Nama yang tampil di bawah halaman |
| `CONTACT` | Opsional. Kontak untuk laporan salah blokir |
| `PORT` | Opsional, default `8080` |

## Menjalankan

```bash
docker build -t blockpage .
docker run -p 8080:8080 -e AGH_URL=... -e AGH_USER=... -e AGH_PASS=... blockpage
```

Domain yang diblokir harus diarahkan ke IP server ini, misalnya lewat custom filtering rule di AdGuard Home:

```
||example.com^$dnsrewrite=IP_SERVER
```

## Kategori

Kategori ditebak dari nama daftar blokir di AdGuard Home, misalnya `gambling` atau `judi` menjadi "Perjudian". Kata kuncinya ada di `CATEGORIES`, sedangkan warna dan rambunya di `THEMES`, keduanya di `server.py`.

## Batasan

- Situs HTTPS menampilkan peringatan sertifikat sebelum halaman ini muncul. Situs dengan HSTS tidak bisa dilanjutkan.
- Iklan di dalam aplikasi atau halaman lain tidak menampilkan halaman ini.
