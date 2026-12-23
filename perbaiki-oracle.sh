#!/usr/bin/env bash
# Mengembalikan firewall bawaan Oracle Cloud (Ubuntu) dan melepas UFW,
# tanpa memutus SSH atau aturan Docker/Easypanel yang sedang berjalan.
# Pakai: sudo bash perbaiki-oracle.sh
set -Eeuo pipefail

RULES=/etc/iptables/rules.v4
POLICY=/usr/sbin/policy-rc.d
BACKUP=/root/backup-firewall-$(date +%Y%m%d-%H%M%S)

die() { printf '[x] %s\n' "$*" >&2; exit 1; }
trap 'printf "[x] Berhenti di baris %s. Jangan reboot. Backup: %s\n" "$LINENO" "$BACKUP" >&2' ERR

[[ $EUID -eq 0 ]] || die "Jalankan dengan sudo."
[[ -s $RULES ]] || die "$RULES tidak ada."
grep -q 'InstanceServices' "$RULES" || die "$RULES bukan aturan bawaan Oracle."
grep -q -- '^-A INPUT .*--dport 22 .*-j ACCEPT' "$RULES" || die "Izin SSH tidak ada di $RULES."
grep -q -- '^-A INPUT -j REJECT' "$RULES" || die "Baris REJECT tidak ada di $RULES."
iptables -S INPUT | grep -- '-j REJECT' >/dev/null || die "Aturan Oracle sedang tidak aktif."
[[ ! -e $POLICY ]] || die "$POLICY sudah ada, periksa dulu."

echo "==> Backup ke $BACKUP"
mkdir -m 700 "$BACKUP"
cp -a /etc/iptables/. "$BACKUP/"
iptables-save >"$BACKUP/aktif.v4"

echo "==> Menyimpan izin port DNS secara permanen"
new=$(mktemp)
awk '
  /^-A INPUT -j REJECT/ && !done {
    print "-A INPUT -p tcp -m multiport --dports 853,8443 -j ACCEPT"
    print "-A INPUT -p udp -m udp --dport 853 -j ACCEPT"
    done = 1
  }
  /^-A INPUT .*(--dports 853,8443|udp --dport 853) -j ACCEPT/ { next }
  { print }' "$RULES" >"$new"
iptables-restore --test "$new" || die "Aturan baru tidak valid, tidak ada yang diubah."
cat "$new" >"$RULES"
rm -f "$new"

# Cegah paket memuat ulang aturan sekarang, karena itu menghapus aturan Docker.
trap 'rm -f "$POLICY"' EXIT
printf '#!/bin/sh\nexit 101\n' >"$POLICY"
chmod 755 "$POLICY"

echo "==> Mengganti UFW dengan pemuat aturan Oracle"
cp -a "$RULES" "$BACKUP/rules.v4.baru"
printf 'iptables-persistent iptables-persistent/%s boolean %s\n' \
  autosave_v4 false autosave_v6 false autosave_done true | debconf-set-selections
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
# Unduh dulu, supaya UFW tidak dilepas kalau internet bermasalah.
apt-get install -yq --download-only iptables-persistent netfilter-persistent
if command -v ufw >/dev/null; then ufw disable; fi
apt-get install -yq iptables-persistent netfilter-persistent
rm -f "$POLICY"

echo "==> Memeriksa hasil"
cmp -s "$RULES" "$BACKUP/rules.v4.baru" || die "$RULES berubah saat instalasi. Jangan reboot."
iptables-restore --test "$RULES"
if [[ -d /run/systemd/system ]]; then
  systemctl enable netfilter-persistent
  systemctl is-enabled netfilter-persistent >/dev/null
fi
iptables -S INPUT | grep -- '-j REJECT' >/dev/null || die "Aturan REJECT hilang. Jangan reboot."
iptables -S OUTPUT | grep InstanceServices >/dev/null || die "Aturan Oracle hilang. Jangan reboot."
iptables -S INPUT
echo
echo "SELESAI. Firewall Oracle sudah kembali dan akan dimuat saat boot."
echo "Backup: $BACKUP"
