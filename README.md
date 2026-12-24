# AdGuard SelfHost

Skrip untuk memasang server DNS terenkripsi sendiri di VPS, mirip NextDNS versi self-hosted. Dibangun di atas [AdGuard Home](https://github.com/AdguardTeam/AdGuardHome).

## Fitur

- DNS-over-TLS, DNS-over-HTTPS, dan DNS-over-QUIC
- Bisa dipakai di Android, iPhone, Windows, dan browser dari jaringan mana pun
- Record DNS Cloudflare dan sertifikat Let's Encrypt dibuat otomatis, termasuk perpanjangannya
- Mode **publik** (siapa pun yang tahu alamatnya) atau **privat** (hanya alamat dengan ID yang kamu buat)
- Bisa satu VPS dengan Easypanel
- Mendukung firewall bawaan image Ubuntu di Oracle Cloud
- [Halaman blokir](blockpage/) yang menjelaskan kenapa sebuah situs diblokir (opsional)
- Uninstaller

## Isi repo

| File | Kegunaan |
|---|---|
| `install-dns.sh` | Memasang server DNS, menambah perangkat, atau mengganti domain |
| `hapus-dns.sh` | Menghapus server DNS dari VPS |
| `perbaiki-oracle.sh` | Memulihkan firewall Oracle Cloud yang telanjur dipasangi UFW |
| `blockpage/` | Aplikasi halaman blokir dan skrip pemasangnya untuk Easypanel |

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

## Mengganti domain

1. Ubah DNS Pribadi di semua HP ke **Otomatis**, karena alamat lama akan berhenti berfungsi.
2. Pastikan domain baru sudah aktif di Cloudflare dan token punya akses ke domain itu.
3. Jalankan lagi installer:

   ```bash
   sudo bash install-dns.sh
   ```

   Isi domain baru. Username, password, mode akses, dan jawaban soal Easypanel harus sama seperti sebelumnya. Pengaturan dan daftar blokir tetap ada.
4. Perbarui alamat di semua perangkat sesuai `/root/dns-info.txt`. Di iPhone, hapus profil lama lalu pasang yang baru.
5. Kalau memakai [halaman blokir](blockpage/), ganti `AGH_URL` di Environment Easypanel, lalu deploy ulang.
6. Setelah semuanya lancar, hapus sertifikat lama, lalu hapus record lamanya di Cloudflare:

   ```bash
   sudo certbot delete --cert-name DOMAIN_LAMA
   ```

## Oracle Cloud

Port harus dibuka di dua tempat:

1. **Security List** di Oracle Console, lewat VCN → Subnet → Security List → Add Ingress Rules. Isi *Destination Port*, kosongkan *Source Port*.
2. **iptables** di dalam VPS. Bagian ini diurus `install-dns.sh`.

Jangan pakai UFW di image Ubuntu Oracle Cloud. UFW bentrok dengan aturan iptables bawaannya, dan di Ubuntu 24.04 pemasangannya mencopot paket yang memuat aturan itu saat boot.

Kalau UFW sudah telanjur terpasang, buat backup Boot Volume, lalu jalankan:

```bash
sudo bash perbaiki-oracle.sh
```

Jangan reboot sebelum muncul `SELESAI`. Skrip ini membuka port 853 dan 8443.

## Satu VPS dengan Easypanel

Easypanel memakai port 80, 443, dan 3000. Pasang Easypanel lebih dulu, lalu jawab `y` saat installer bertanya. AdGuard Home akan memakai 8443 dan 3053.

Supaya panel bisa dibuka tanpa `:8443`, pakai subdomain terpisah lewat Cloudflare, misalnya `panel.example.com`:

1. Tambah record A `panel` ke IP VPS dengan status **Proxied**.
2. Buat **Origin Rule** untuk hostname itu, dengan *Destination Port* `8443`.
3. Buat **Configuration Rule** untuk hostname itu, dengan SSL **Full**.

Record `dns` dan `*.dns` harus tetap **DNS only**, karena proxy Cloudflare tidak meneruskan port 853.

## Daftar blokir

AdGuard Home bawaan hanya memuat satu daftar. Kalau masih banyak iklan yang lolos, tambahkan HaGeZi Pro lewat **Filters → DNS blocklists → Add a custom list**:

```
https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/pro.txt
```

Iklan YouTube tidak bisa diblokir dengan andal lewat DNS, karena sering memakai domain yang sama dengan videonya. Aturan uBlock Origin untuk YouTube juga tidak berlaku di AdGuard Home. Pakai uBlock Origin langsung di browser.

## Mengatasi masalah

| Masalah | Penyebab dan solusi |
|---|---|
| Internet HP mati | Ubah DNS Pribadi ke **Otomatis**, lalu periksa servernya |
| Domain tidak bisa diakses dari luar, tapi tes lokal berhasil | Port 853 atau 8443 belum dibuka di firewall penyedia VPS |
| `Connection refused` saat membuka situs yang diblokir | Normal. Itu tanda blokirnya bekerja |
| Peringatan sertifikat di panel | Buka lewat domain lengkap dengan port-nya, bukan lewat IP |
| Iklan masih lolos | Cari domainnya di Query Log. Kalau tidak ada, HP tidak memakai DNS ini: periksa VPN dan Secure DNS di browser |
| Situs atau aplikasi rusak | Cari domainnya di Query Log, lalu klik **Unblock** |
| Login ditolak padahal password benar | Setelah 5 kali salah, AdGuard Home mengunci login 15 menit |

Perintah untuk memeriksa server:

```bash
systemctl status AdGuardHome
sudo journalctl -u AdGuardHome -n 50 --no-pager
sudo certbot renew --dry-run
kdig +short +tls-ca +tls-host=dns.example.com @127.0.0.1 example.com
```

## Menghapus

Ubah dulu DNS Pribadi di semua HP ke **Otomatis**, lalu:

```bash
sudo bash hapus-dns.sh
```

Skrip ini menghapus AdGuard Home, sertifikat, izin port, dan sambungan halaman blokir di Traefik, lalu mengembalikan DNS bawaan VPS. Record di Cloudflare dihapus kalau kamu menyetujuinya. Pengaturan AdGuard Home disimpan di `/root/backup-adguard-*.tar.gz`, tetapi statistik dan log tidak ikut.

Easypanel, Docker, UFW, dan izin SSH tidak disentuh. App halaman blokir, port di firewall penyedia VPS, dan API token Cloudflare perlu dihapus manual.

## Keamanan dan privasi

- Token Cloudflare disimpan di `/root/.secrets/cloudflare.ini` untuk perpanjangan sertifikat. Jangan dihapus dan jangan di-commit.
- Halaman login admin bisa diakses dari internet. Pakai password yang panjang dan unik.
- Admin bisa melihat domain yang diakses pengguna di Query Log. Kalau DNS dibagikan, beri tahu penggunanya dan pertimbangkan **Anonymize client IP** atau matikan log.

## Batasan

- Semua pengaturan dikelola satu admin. Pengguna tidak bisa mendaftar atau mengatur blokirnya sendiri.
- Perangkat yang hanya menerima alamat IP sebagai DNS, seperti sebagian router dan TV, tidak didukung.

## Lisensi

Skrip di repo ini memakai lisensi [MIT](LICENSE). AdGuard Home adalah proyek terpisah dengan lisensinya sendiri (GPL-3.0). Repo ini tidak berafiliasi dengan AdGuard.
