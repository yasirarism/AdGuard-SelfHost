#!/usr/bin/env bash
# Menghapus AdGuard Home dan semua yang dibuat install-dns.sh.
# Easypanel, Docker, UFW, dan izin SSH tidak disentuh.
# Pakai: sudo bash hapus-dns.sh
set -Eeuo pipefail
umask 077

AGH_DIR=${AGH_DIR:-/opt/AdGuardHome}
YAML=$AGH_DIR/AdGuardHome.yaml
CF_API=${CF_API:-https://api.cloudflare.com/client/v4}
CF_INI=/root/.secrets/cloudflare.ini
TRAEFIK_CUSTOM=${TRAEFIK_CUSTOM:-/etc/easypanel/traefik/config/custom.yaml}
RULES=/etc/iptables/rules.v4
RESOLVED=/etc/systemd/resolved.conf.d/adguardhome.conf
BACKUP=/root/backup-adguard-$(date +%Y%m%d-%H%M%S).tar.gz

info() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }
yes_no() { local a; read -rp "$1 [y/N] " a; [[ ${a,,} == y ]]; }
trap 'printf "\n[x] Gagal di baris %s. Skrip aman dijalankan ulang.\n" "$LINENO" >&2' ERR

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

tls_value() { # nilai dari bagian 'tls:' di AdGuardHome.yaml
  awk -v k="  $1:" '/^tls:/{t=1;next} /^[^ ]/{t=0} t && index($0,k)==1{print $2; exit}' "$YAML" | tr -d "\"'"
}

read_config() {
  DOMAIN='' HTTPS_PORT=443
  if [[ -s $YAML ]]; then
    DOMAIN=$(tls_value server_name)
    HTTPS_PORT=$(tls_value port_https)
  else
    warn "AdGuard Home tidak ditemukan. Hanya sisa-sisanya yang dibersihkan."
    read -rp "Domain DNS yang dulu dipakai (kosongkan kalau lupa): " DOMAIN
    if yes_no "Dulu dipakai bareng Easypanel (port 8443)?"; then HTTPS_PORT=8443; fi
  fi
  [[ -z $DOMAIN || $DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "Domain tidak valid: $DOMAIN"
  [[ $HTTPS_PORT =~ ^[0-9]+$ ]] || HTTPS_PORT=443
}

confirm() {
  cat <<EOF

Yang akan dihapus:
  - AdGuard Home beserta statistik, log, dan pengaturannya
  - Sertifikat TLS ${DOMAIN:-(domain tidak diketahui)}
  - Izin firewall port 853 dan $HTTPS_PORT
  - Sambungan halaman blokir di Traefik, kalau ada

Sebelum lanjut, ubah DNS Pribadi di semua HP ke Otomatis.
Kalau tidak, internet di HP itu akan mati.

EOF
  local a
  read -rp "Ketik HAPUS untuk melanjutkan: " a
  [[ $a == HAPUS ]] || die "Dibatalkan, tidak ada yang diubah."
}

backup() {
  [[ -s $YAML ]] || return 0
  info "Menyimpan backup pengaturan"
  tar -czf "$BACKUP" -C "$AGH_DIR" AdGuardHome.yaml
  echo "$BACKUP"
}

remove_block_page() {
  [[ -f $TRAEFIK_CUSTOM ]] || return 0
  local first=''
  read -r first <"$TRAEFIK_CUSTOM" || true
  if [[ $first == '# dibuat oleh pasang-blockpage.py' ]]; then
    info "Melepas halaman blokir dari Traefik"
    rm -f "$TRAEFIK_CUSTOM"
  fi
}

remove_agh() {
  [[ -d $AGH_DIR ]] || return 0
  info "Menghapus AdGuard Home"
  systemctl stop AdGuardHome 2>/dev/null || true
  if [[ -x $AGH_DIR/AdGuardHome ]]; then
    "$AGH_DIR/AdGuardHome" -s uninstall || warn "Service sudah tidak terdaftar."
  fi
  rm -rf -- "${AGH_DIR:?}"
  rm -f /root/dns-info.txt
}

restore_resolver() {
  [[ -f $RESOLVED ]] || return 0
  info "Mengembalikan DNS bawaan VPS"
  rm -f "$RESOLVED"
  systemctl restart systemd-resolved
  if [[ -e /run/systemd/resolve/stub-resolv.conf ]]; then
    ln -sf ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  fi
  sleep 1
  getent hosts github.com >/dev/null || warn "VPS belum bisa membaca domain. Cek: resolvectl status"
}

close_live() { while iptables -C INPUT "$@" 2>/dev/null; do iptables -D INPUT "$@"; done; }

close_firewall() {
  info "Menutup port"
  local ports=(853) p
  # 443 bisa jadi sudah dipakai web lain, jadi hanya ditutup kalau kosong.
  if [[ $HTTPS_PORT != 443 || -z $(ss -Hltn 'sport = :443') ]]; then ports+=("$HTTPS_PORT"); fi

  if grep -qs InstanceServices "$RULES"; then
    close_live -p udp -m udp --dport 853 -j ACCEPT
    close_live -p tcp -m multiport --dports 853,8443 -j ACCEPT
    cp -a "$RULES" "$TMP/rules"
    sed -i -e '/^-A INPUT -p udp -m udp --dport 853 -j ACCEPT$/d' \
           -e '/^-A INPUT -p tcp -m multiport --dports 853,8443 -j ACCEPT$/d' "$TMP/rules"
    for p in "${ports[@]}"; do
      close_live -p tcp -m tcp --dport "$p" -j ACCEPT
      sed -i "/^-A INPUT -p tcp -m tcp --dport $p -j ACCEPT\$/d" "$TMP/rules"
    done
    iptables-restore --test "$TMP/rules" || die "Aturan iptables tidak valid, $RULES tidak diubah."
    cat "$TMP/rules" >"$RULES"
  elif command -v ufw >/dev/null; then
    ufw delete allow 853/udp >/dev/null || true
    for p in "${ports[@]}"; do ufw delete allow "$p/tcp" >/dev/null || true; done
  fi
  echo "Ditutup: ${ports[*]}/tcp dan 853/udp"
}

cf() { # cf METHOD PATH
  local out
  out=$(curl -sS -X "$1" -K "$TMP/cf.curl" "$CF_API$2") || return 1
  jq -e '.success' >/dev/null 2>&1 <<<"$out" || return 1
  printf '%s' "$out"
}

remove_dns_records() {
  [[ -n $DOMAIN && -s $CF_INI ]] || return 0
  yes_no "Hapus juga record $DOMAIN dan *.$DOMAIN di Cloudflare?" || return 0
  info "Menghapus record DNS"
  local token ip zone=$DOMAIN zone_id='' res name id
  token=$(sed -n 's/^dns_cloudflare_api_token *= *//p' "$CF_INI")
  printf 'header = "Authorization: Bearer %s"\n' "$token" >"$TMP/cf.curl"
  ip=$(curl -4fsS "${IP_URL:-https://api.ipify.org}") || { warn "IP publik tidak terbaca, record dilewati."; return 0; }
  while [[ $zone == *.* ]]; do
    res=$(cf GET "/zones?name=$zone") || { warn "Cloudflare menolak, hapus record secara manual."; return 0; }
    zone_id=$(jq -r '.result[0].id // empty' <<<"$res")
    [[ -z $zone_id ]] || break
    zone=${zone#*.}
  done
  [[ -n $zone_id ]] || { warn "Domain tidak ditemukan di Cloudflare."; return 0; }
  for name in "$DOMAIN" "*.$DOMAIN"; do
    res=$(cf GET "/zones/$zone_id/dns_records?type=A&name=$name") || { warn "$name gagal dibaca."; continue; }
    # Hanya record yang mengarah ke VPS ini.
    for id in $(jq -r --arg ip "$ip" '.result[] | select(.content==$ip) | .id' <<<"$res"); do
      if cf DELETE "/zones/$zone_id/dns_records/$id" >/dev/null; then echo "Dihapus: $name"; else warn "$name gagal dihapus."; fi
    done
  done
}

remove_certificate() {
  if [[ -n $DOMAIN && -d /etc/letsencrypt/live/$DOMAIN ]]; then
    info "Menghapus sertifikat"
    certbot delete --non-interactive --cert-name "$DOMAIN" || warn "Sertifikat gagal dihapus."
  fi
  [[ -f $CF_INI ]] || return 0
  if grep -qsF "$CF_INI" /etc/letsencrypt/renewal/*.conf; then
    warn "Token Cloudflare dibiarkan, karena masih dipakai sertifikat lain."
  else
    rm -f "$CF_INI"
    rmdir "$(dirname "$CF_INI")" 2>/dev/null || true
    echo "Token Cloudflare di VPS dihapus."
  fi
}

show_result() {
  info "SELESAI. AdGuard Home sudah dihapus."
  [[ ! -f $BACKUP ]] || echo "Backup pengaturan: $BACKUP"
  cat <<'EOF'

Yang perlu dihapus sendiri, kalau ada:
  - App halaman blokir di Easypanel
  - Port 853 dan 8443 di firewall penyedia VPS (Security List di Oracle)
  - API token di dashboard Cloudflare
  - Record dan rule tambahan di Cloudflare, misalnya untuk panel
Paket umum seperti certbot, jq, dan curl dibiarkan terpasang.
EOF
}

main() {
  [[ $EUID -eq 0 ]] || die "Jalankan sebagai root: sudo bash hapus-dns.sh"
  [[ -t 0 ]] || die "Jalankan langsung di terminal."
  read_config
  confirm
  backup
  remove_block_page
  remove_dns_records
  remove_agh
  restore_resolver
  close_firewall
  remove_certificate
  show_result
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
