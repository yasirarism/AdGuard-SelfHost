# AdGuard SelfHost

Skrip untuk memasang server DNS terenkripsi sendiri di VPS, mirip NextDNS versi self-hosted. Dibangun di atas [AdGuard Home](https://github.com/AdguardTeam/AdGuardHome).

## Fitur

- DNS-over-TLS, DNS-over-HTTPS, dan DNS-over-QUIC
- Bisa dipakai di Android, iPhone, Windows, dan browser dari jaringan mana pun
- Record DNS Cloudflare dan sertifikat Let's Encrypt dibuat otomatis, termasuk perpanjangannya
- Mode **publik** (siapa pun yang tahu alamatnya) atau **privat** (hanya alamat dengan ID yang kamu buat)
- Bisa satu VPS dengan Easypanel
- Mendukung firewall bawaan image Ubuntu di Oracle Cloud

## Kebutuhan

- VPS Ubuntu 22.04+ atau Debian 12+ (amd64 atau arm64) dengan IPv4 publik dan akses root
- Domain yang DNS-nya dikelola Cloudflare
- API token Cloudflare dari template **Edit zone DNS**, dibatasi ke domain yang dipakai

## Instalasi

Di VPS:

```bash
git clone https://github.com/yasirarism/AdGuard-SelfHost.git
cd AdGuard-SelfHost
sudo bash install-dns.sh
```

Skrip menanyakan domain, email, token Cloudflare, akun admin, mode akses, dan apakah VPS dipakai bersama Easypanel. Alamat untuk tiap perangkat ditampilkan di akhir dan disimpan di `/root/dns-info.txt`.

Kalau penyedia VPS punya firewall sendiri (misalnya Security List di Oracle Cloud), buka port publik di bawah secara manual.

## Port

| Port | Kegunaan | Publik |
|---|---|---|
| 853/tcp | DNS-over-TLS (Android) | Ya |
| 853/udp | DNS-over-QUIC | Ya |
| 443/tcp | Panel admin dan DNS-over-HTTPS | Ya |
| 8443/tcp | Pengganti 443 kalau berbagi VPS dengan Easypanel | Ya |
| 3000 atau 3053 | Panel admin tanpa HTTPS | Tidak |
| 53 | DNS biasa | Tidak |

Jangan buka port 53 ke publik, karena resolver terbuka bisa disalahgunakan untuk serangan DDoS.

## Menghubungkan perangkat

Contoh untuk mode publik dengan domain `dns.example.com`. Kalau berbagi VPS dengan Easypanel, tambahkan `:8443` pada alamat yang diawali `https://`.

| Perangkat | Pengaturan |
|---|---|
| Android 9+ | DNS Pribadi: `dns.example.com` |
| Windows 11, Chrome, Firefox | `https://dns.example.com/dns-query` |
| iPhone, iPad | Buka link profil dari `/root/dns-info.txt` di Safari |
| Panel admin | `https://dns.example.com` |

Di mode privat, pakai alamat ber-ID yang ditampilkan skrip, misalnya `hp-1a2b3c4d5e.dns.example.com`.

Untuk menambah perangkat di mode privat, jalankan lagi skripnya dengan akun admin yang sama. File `/root/dns-info.txt` akan ditimpa, jadi salin dulu isinya.

## Oracle Cloud

Jangan pakai UFW di image Ubuntu Oracle Cloud, karena bentrok dengan aturan iptables bawaannya. `install-dns.sh` mendeteksi Oracle dan membuka port langsung di iptables.

Kalau UFW sudah telanjur terpasang, buat backup Boot Volume, lalu jalankan:

```bash
sudo bash perbaiki-oracle.sh
```

Skrip itu melepas UFW, memasang lagi pemuat aturan Oracle, dan membuka port 853 dan 8443. Jangan reboot sebelum muncul `SELESAI`.

## Halaman blokir (eksperimental)

Folder [`blockpage/`](blockpage/) berisi halaman yang menjelaskan kenapa sebuah situs diblokir. Pemasangannya terpisah dan belum termasuk di installer.

## Mengecek masalah

```bash
systemctl status AdGuardHome
sudo journalctl -u AdGuardHome -n 50 --no-pager
sudo certbot renew --dry-run
kdig +short +tls-ca +tls-host=dns.example.com @127.0.0.1 example.com
```

Kalau tes lokal berhasil tetapi dari luar gagal, periksa firewall penyedia VPS.

## Keamanan dan privasi

- Token Cloudflare disimpan di `/root/.secrets/cloudflare.ini` untuk perpanjangan sertifikat. Jangan dihapus dan jangan di-commit.
- Halaman login admin bisa diakses dari internet. Pakai password yang panjang dan unik.
- Admin bisa melihat domain yang diakses pengguna di Query Log. Kalau DNS dibagikan, beri tahu penggunanya dan pertimbangkan **Anonymize client IP** atau matikan log.

## Batasan

- Semua pengaturan dikelola satu admin. Pengguna tidak bisa mendaftar atau mengatur blokirnya sendiri.
- Perangkat yang hanya menerima alamat IP sebagai DNS, seperti sebagian router dan TV, tidak didukung.

## Lisensi

Skrip di repo ini memakai lisensi [MIT](LICENSE). AdGuard Home adalah proyek terpisah dengan lisensinya sendiri (GPL-3.0). Repo ini tidak berafiliasi dengan AdGuard.
