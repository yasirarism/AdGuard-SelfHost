# Halaman blokir

Halaman yang muncul saat pengguna membuka domain yang diblokir AdGuard Home. Nama domain, kategori, dan daftar pemblokirnya diambil otomatis dari API AdGuard Home. Hanya memakai pustaka standar Python.

## Memasang di Easypanel

### 1. Deploy aplikasinya

Buat App baru dengan sumber GitHub:

| Kolom | Isi |
|---|---|
| Build Path | `/blockpage` |
| Build | Dockerfile |
| File | `Dockerfile` |

Isi menu **Environment**:

| Variabel | Isi |
|---|---|
| `AGH_URL` | Alamat AdGuard Home, misalnya `https://dns.example.com:8443` |
| `AGH_USER`, `AGH_PASS` | Akun admin AdGuard Home. Jangan di-commit |
| `AGH_IP` | Opsional. IP tujuan koneksi, kalau `AGH_URL` tidak terjangkau dari container |
| `BRAND` | Opsional. Nama yang tampil di bawah halaman |
| `CONTACT` | Opsional. Kontak untuk laporan salah blokir |

Aplikasi mendengarkan di port `8080`. App ini tidak perlu diberi domain.

### 2. Sambungkan ke Traefik

Di VPS, dari folder repo ini:

```bash
sudo python3 blockpage/pasang-blockpage.py NAMAPROYEK_NAMAAPP
```

Nama service bisa dilihat dengan `sudo docker service ls`. Skrip ini hanya menulis `custom.yaml`, mengetes semua domain aplikasi sebelum dan sesudahnya, dan membatalkan perubahan kalau ada yang terganggu. Domain `doubleclick.net` harus diblokir AdGuard Home, karena dipakai untuk tes.

Untuk melepasnya:

```bash
sudo python3 blockpage/pasang-blockpage.py --hapus
```

### 3. Arahkan domain yang diblokir

**Untuk semua blokir:** di AdGuard Home, buka **Settings → DNS settings → Blocking mode → Custom IP**. Isi IPv4 dengan IP VPS dan IPv6 dengan `::`. IPv6 wajib diisi.

**Untuk situs tertentu saja:** biarkan mode **Default**, lalu tambahkan custom filtering rule:

```
||example.com^$dnsrewrite=IP_VPS
```

Dengan mode Custom IP, semua permintaan iklan ikut masuk ke VPS. Kalau terasa berat, pakai cara kedua.

## Kategori

Kategori ditebak dari nama daftar blokir di AdGuard Home, misalnya `gambling` atau `judi` menjadi "Perjudian". Kata kuncinya ada di `CATEGORIES`, sedangkan warna dan rambunya di `THEMES`, keduanya di `server.py`.

## Mengatasi masalah

| Masalah | Solusi |
|---|---|
| `page.html not found` saat build | Isi Build Path dengan `/blockpage` |
| 502 dari skrip pemasang | Periksa nama service, dan pastikan app sudah berjalan |
| 503 dari skrip pemasang | Periksa `AGH_URL`, `AGH_USER`, dan `AGH_PASS`. Kalau log berisi `timed out`, coba `AGH_IP=172.17.0.1`. Setelah 5 kali password salah, AdGuard Home mengunci login 15 menit |
| "Tidak ditemukan" | Normal untuk domain yang tidak diblokir |
| `Connection refused` | Domain masih dijawab `0.0.0.0`. Ikuti langkah 3 |

## Batasan

- Situs HTTPS menampilkan peringatan sertifikat sebelum halaman ini muncul. Situs dengan HSTS tidak bisa dilanjutkan.
- Iklan di dalam aplikasi atau halaman lain tidak menampilkan halaman ini.
