#!/usr/bin/env bash
# Auto installer server DNS pribadi (AdGuard Home + DoH/DoT/DoQ)
# Untuk Ubuntu 22.04+ / Debian 12+, domain dikelola di Cloudflare.
# Pakai: sudo bash install-dns.sh
set -Eeuo pipefail
umask 077

AGH_DIR=/opt/AdGuardHome
WEB_PORT=3000
HTTPS_PORT=443
SHARED=n
CF_API=https://api.cloudflare.com/client/v4
CF_INI=/root/.secrets/cloudflare.ini
INFO=/root/dns-info.txt

info() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }
trap 'printf "\n[x] Gagal di baris %s. Perbaiki lalu jalankan ulang skrip ini.\n" "$LINENO" >&2' ERR

TMP=$(mktemp -d)
SETUP_PID=
trap '[[ -z $SETUP_PID ]] || kill "$SETUP_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

check_system() {
  [[ $EUID -eq 0 ]] || die "Jalankan sebagai root: sudo bash install-dns.sh"
  [[ -t 0 ]] || die "Simpan dulu filenya, jangan dijalankan lewat 'curl | bash'."
  command -v apt-get >/dev/null || die "Hanya mendukung Ubuntu/Debian."
  command -v ss >/dev/null || { apt-get update -q; apt-get install -yq iproute2; }
  [[ -d /run/systemd/system ]] || die "Butuh systemd (VPS KVM biasa sudah punya)."
}

ask_input() {
  read -rp "Domain DNS (contoh: dns.domainmu.com): " DOMAIN
  DOMAIN=${DOMAIN,,}
  [[ $DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "Domain tidak valid."

  read -rp "Email (untuk Let's Encrypt): " EMAIL
  [[ $EMAIL == *@*.* ]] || die "Email tidak valid."

  read -rsp "Cloudflare API token (izin Zone > DNS > Edit): " CF_TOKEN; echo
  [[ $CF_TOKEN =~ ^[A-Za-z0-9_-]+$ ]] || die "Token tidak valid."

  read -rp "Username admin [admin]: " ADMIN_USER
  ADMIN_USER=${ADMIN_USER:-admin}
  [[ $ADMIN_USER =~ ^[A-Za-z0-9_.-]+$ ]] || die "Username hanya huruf, angka, _ . -"

  local again
  read -rsp "Password admin (min. 12 karakter): " ADMIN_PASS; echo
  [[ ${#ADMIN_PASS} -ge 12 ]] || die "Password terlalu pendek."
  read -rsp "Ulangi password: " again; echo
  [[ $ADMIN_PASS == "$again" ]] || die "Password tidak sama."

  echo "Mode akses:"
  echo "  1) Publik  - siapa pun yang tahu alamatnya bisa pakai"
  echo "  2) Privat  - hanya alamat dengan ID yang kamu buat"
  read -rp "Pilih [1]: " MODE
  MODE=${MODE:-1}
  CLIENT_IDS=()
  case $MODE in
    1) ;;
    2) read -rp "Nama perangkat, pisahkan koma [hp,laptop]: " DEVICES
       make_client_ids "${DEVICES:-hp,laptop}" ;;
    *) die "Pilih 1 atau 2." ;;
  esac
}

port_busy() { [[ -n $(ss -Hltn "sport = :$1") ]]; }

# Easypanel/Traefik memakai 80, 443, 3000. Kalau berbagi VPS, pakai port lain.
choose_ports() {
  local def=n ans p
  if [[ -d /etc/easypanel ]]; then
    def=y
  elif [[ ! -s $AGH_DIR/AdGuardHome.yaml ]] && { port_busy 443 || port_busy 3000; }; then
    def=y
  elif grep -q 'port_https: 8443' "$AGH_DIR/AdGuardHome.yaml" 2>/dev/null; then
    def=y
  fi
  read -rp "VPS ini dipakai bareng Easypanel atau web lain? (y/n) [$def]: " ans
  SHARED=${ans:-$def}; SHARED=${SHARED,,}
  [[ $SHARED == [yn] ]] || die "Jawab y atau n."
  if [[ $SHARED == y ]]; then WEB_PORT=3053 HTTPS_PORT=8443; fi

  [[ ! -s $AGH_DIR/AdGuardHome.yaml ]] || return 0
  for p in "$WEB_PORT" "$HTTPS_PORT" 853; do
    ! port_busy "$p" || die "Port $p sudah dipakai program lain. Cek: ss -ltnp | grep :$p"
  done
}

# Tiap nama diberi akhiran acak supaya ID tidak mudah ditebak orang lain.
make_client_ids() {
  local name names
  CLIENT_IDS=()
  IFS=',' read -ra names <<<"${1,,}"
  for name in "${names[@]}"; do
    name=${name// /}
    [[ -n $name ]] || continue
    [[ $name =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] ||
      die "Nama perangkat '$name' tidak valid (huruf kecil, angka, strip)."
    CLIENT_IDS+=("$name-$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n')")
  done
  [[ ${#CLIENT_IDS[@]} -gt 0 ]] || die "Minimal satu perangkat."
}

install_packages() {
  info "Memasang paket"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -yq curl jq certbot python3-certbot-dns-cloudflare knot-dnsutils
}

# Image Ubuntu Oracle Cloud punya aturan iptables sendiri. UFW bentrok dengannya
# dan mencopot pemuat aturan itu, jadi di sana port dibuka langsung di iptables.
is_oracle() {
  grep -qi oraclecloud /sys/class/dmi/id/chassis_asset_tag 2>/dev/null ||
    grep -qs InstanceServices /etc/iptables/rules.v4
}

open_oracle_port() { # open_oracle_port PROTO PORT
  local rules=/etc/iptables/rules.v4 n
  local -a rule=(-p "$1" -m "$1" --dport "$2" -j ACCEPT)
  if ! iptables -C INPUT "${rule[@]}" 2>/dev/null; then
    n=$(iptables -L INPUT -n --line-numbers | awk '$2=="REJECT" && !x {x=$1} END {print x}')
    iptables -I INPUT "${n:-1}" "${rule[@]}"
  fi
  if ! grep -qxF -- "-A INPUT ${rule[*]}" "$rules"; then
    awk -v r="-A INPUT ${rule[*]}" '/^-A INPUT -j REJECT/ && !d {print r; d=1} {print}' "$rules" >"$TMP/rules.v4"
    iptables-restore --test "$TMP/rules.v4" || die "Aturan iptables tidak valid."
    cat "$TMP/rules.v4" >"$rules"
  fi
}

setup_firewall() {
  info "Mengatur firewall"
  if is_oracle; then
    [[ -x /usr/sbin/netfilter-persistent && -s /etc/iptables/rules.v4 ]] ||
      die "Firewall bawaan Oracle tidak lengkap. Jalankan perbaiki-oracle.sh dulu."
    [[ -e /root/rules.v4.asli ]] || cp -a /etc/iptables/rules.v4 /root/rules.v4.asli
    open_oracle_port tcp "$HTTPS_PORT"
    open_oracle_port tcp 853
    open_oracle_port udp 853
    warn "Oracle Cloud: buka juga port ini di Security List lewat Oracle Console."
    return
  fi
  apt-get install -yq ufw
  local ports p
  # Izinkan port SSH yang benar-benar dipakai supaya kamu tidak terkunci.
  ports=$( { sshd -T 2>/dev/null | awk '$1=="port"{print $2}'
             ss -Hltnp 2>/dev/null | awk '/sshd/{n=split($4,a,":"); print a[n]}'
             awk '{print $4}' <<<"${SSH_CONNECTION:-}"; } | grep -E '^[0-9]+$' | sort -un || true)
  for p in ${ports:-22}; do ufw allow "$p/tcp" >/dev/null; echo "SSH diizinkan: port $p"; done
  if [[ $SHARED == y ]]; then
    for p in 80 443 3000; do ufw allow "$p/tcp" >/dev/null; done
  fi
  ufw allow "$HTTPS_PORT/tcp" >/dev/null
  ufw allow 853/tcp >/dev/null
  ufw allow 853/udp >/dev/null
  ufw --force enable
}

cf() { # cf METHOD PATH [JSON]
  local out
  out=$(curl -sS -X "$1" -K "$TMP/cf.curl" -H 'Content-Type: application/json' \
        ${3:+--data "$3"} "$CF_API$2") || die "Tidak bisa menghubungi Cloudflare."
  jq -e '.success' >/dev/null 2>&1 <<<"$out" ||
    die "Cloudflare menolak: $(jq -r '[.errors[]?.message]|join("; ")' <<<"$out" 2>/dev/null)"
  printf '%s' "$out"
}

setup_dns_records() {
  info "Membuat record DNS di Cloudflare"
  printf 'header = "Authorization: Bearer %s"\n' "$CF_TOKEN" >"$TMP/cf.curl"
  local ip zone=$DOMAIN zone_id='' res name found count body
  ip=$(curl -4fsS https://api.ipify.org) || die "Tidak bisa membaca IP publik."
  [[ $ip =~ ^[0-9]+(\.[0-9]+){3}$ ]] || die "IP publik tidak valid: $ip"

  while [[ $zone == *.* ]]; do
    res=$(cf GET "/zones?name=$zone")
    zone_id=$(jq -r '.result[0].id // empty' <<<"$res")
    [[ -z $zone_id ]] || break
    zone=${zone#*.}
  done
  [[ -n $zone_id ]] || die "Domain tidak ditemukan di akun Cloudflare dari token ini."

  for name in "$DOMAIN" "*.$DOMAIN"; do
    res=$(cf GET "/zones/$zone_id/dns_records?type=A&name=$name")
    count=$(jq '.result|length' <<<"$res")
    found=$(jq -r '.result[0].content // empty' <<<"$res")
    body=$(jq -nc --arg n "$name" --arg ip "$ip" \
      '{type:"A",name:$n,content:$ip,ttl:300,proxied:false}')
    if [[ $count -eq 0 ]]; then
      cf POST "/zones/$zone_id/dns_records" "$body" >/dev/null
    elif [[ $count -gt 1 ]]; then
      die "$name punya beberapa record A. Rapikan dulu di Cloudflare."
    else
      if [[ $found != "$ip" ]]; then
        warn "$name sekarang mengarah ke $found."
        read -rp "Ganti ke $ip? [y/N] " ok
        [[ ${ok,,} == y ]] || die "Dibatalkan, record tidak diubah."
      fi
      cf PATCH "/zones/$zone_id/dns_records/$(jq -r '.result[0].id' <<<"$res")" "$body" >/dev/null
    fi
    echo "$name -> $ip"
  done
}

setup_certificate() {
  info "Membuat sertifikat TLS"
  mkdir -p "$(dirname "$CF_INI")"
  printf 'dns_cloudflare_api_token = %s\n' "$CF_TOKEN" >"$CF_INI"
  chmod 600 "$CF_INI"
  certbot certonly --non-interactive --agree-tos -m "$EMAIL" \
    --dns-cloudflare --dns-cloudflare-credentials "$CF_INI" \
    --dns-cloudflare-propagation-seconds 30 \
    --cert-name "$DOMAIN" -d "$DOMAIN" -d "*.$DOMAIN" \
    --keep-until-expiring \
    --deploy-hook "systemctl try-restart AdGuardHome"
}

free_port_53() {
  systemctl is-active --quiet systemd-resolved || return 0
  info "Membebaskan port 53 dari systemd-resolved"
  mkdir -p /etc/systemd/resolved.conf.d
  printf '[Resolve]\nDNS=1.1.1.1 9.9.9.9\nDNSStubListener=no\n' \
    >/etc/systemd/resolved.conf.d/adguardhome.conf
  chmod 755 /etc/systemd/resolved.conf.d
  chmod 644 /etc/systemd/resolved.conf.d/adguardhome.conf
  ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
  systemctl restart systemd-resolved
}

install_agh() {
  if [[ -s $AGH_DIR/AdGuardHome.yaml ]]; then
    info "AdGuard Home sudah terpasang, menyesuaikan port"
    systemctl stop AdGuardHome || true
    # Hanya mengubah alamat web di bagian 'http:'.
    sed -i -E "/^http:/,/^[a-z]/ s/^(  address: ).*/\\10.0.0.0:$WEB_PORT/" "$AGH_DIR/AdGuardHome.yaml"
    systemctl start AdGuardHome
    return
  fi
  info "Memasang AdGuard Home"
  download_agh
  # Setup awal selalu memakai port 3000, jadi dijalankan sementara di port pilihan.
  "$AGH_DIR/AdGuardHome" --no-check-update --web-addr "0.0.0.0:$WEB_PORT" >"$TMP/agh.log" 2>&1 &
  SETUP_PID=$!
  local body
  : >"$TMP/agh.curl"
  wait_agh
  body=$(U=$ADMIN_USER P=$ADMIN_PASS W=$WEB_PORT jq -nc \
    '{web:{ip:"0.0.0.0",port:(env.W|tonumber)},dns:{ip:"0.0.0.0",port:53},username:env.U,password:env.P}')
  agh /install/configure "$body"
  sleep 2
  kill "$SETUP_PID" 2>/dev/null || true
  wait "$SETUP_PID" 2>/dev/null || true
  SETUP_PID=
  [[ -s $AGH_DIR/AdGuardHome.yaml ]] || die "Setup awal AdGuard Home gagal."
  start_service
}

start_service() { "$AGH_DIR/AdGuardHome" -s install; }

download_agh() {
  local arch file base=https://github.com/AdguardTeam/AdGuardHome/releases/latest/download
  case $(uname -m) in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *) die "Arsitektur $(uname -m) belum didukung." ;;
  esac
  file=AdGuardHome_linux_$arch.tar.gz
  curl -fsSL -o "$TMP/$file" "$base/$file"
  curl -fsSL -o "$TMP/checksums.txt" "$base/checksums.txt"
  (cd "$TMP" && grep "/$file\$" checksums.txt | sha256sum -c -) || die "Checksum unduhan tidak cocok."
  tar -xzf "$TMP/$file" -C /opt
}

agh() { # agh PATH JSON
  local code
  code=$(printf '%s' "$2" | curl -sS -K "$TMP/agh.curl" -o "$TMP/agh.out" -w '%{http_code}' \
    -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$WEB_PORT/control$1") || die "AdGuard Home tidak merespons."
  [[ $code != 401 ]] || die "Password salah. Pakai password admin yang sudah pernah dibuat."
  [[ $code == 200 ]] || die "AdGuard Home menolak $1 ($code): $(cat "$TMP/agh.out")"
}

wait_agh() {
  local _
  for _ in {1..30}; do
    curl -s -o /dev/null "http://127.0.0.1:$WEB_PORT/" && return
    sleep 1
  done
  die "AdGuard Home tidak menyala. Cek: journalctl -u AdGuardHome"
}

configure_agh() {
  info "Mengatur AdGuard Home"
  local esc cert=/etc/letsencrypt/live/$DOMAIN ids body
  esc=${ADMIN_PASS//\\/\\\\}; esc=${esc//\"/\\\"}
  : >"$TMP/agh.curl"
  wait_agh

  printf 'user = "%s:%s"\n' "$ADMIN_USER" "$esc" >"$TMP/agh.curl"

  # Batasi akses lebih dulu, baru nyalakan port publik.
  curl -fsS -K "$TMP/agh.curl" "http://127.0.0.1:$WEB_PORT/control/access/list" >"$TMP/access.json" ||
    die "Gagal login ke AdGuard Home. Cek username/password."
  ids=$(printf '%s\n' "${CLIENT_IDS[@]}" | jq -R 'select(length > 0)' | jq -sc .)
  # Mode publik: daftar izin dikosongkan, artinya semua boleh memakai.
  body=$(jq -c --argjson new "$ids" --arg mode "$MODE" '{
      allowed_clients: (if $mode == "1" then []
        else (((.allowed_clients // []) + ["127.0.0.1"] + $new) | unique) end),
      disallowed_clients: (.disallowed_clients // []),
      blocked_hosts: (.blocked_hosts // [])}' "$TMP/access.json")
  agh /access/set "$body"

  body=$(jq -nc --argjson hp "$HTTPS_PORT" --arg d "$DOMAIN" --arg c "$cert/fullchain.pem" --arg k "$cert/privkey.pem" '{
      enabled:true, server_name:$d, force_https:false,
      port_https:$hp, port_dns_over_tls:853, port_dns_over_quic:853,
      certificate_chain:"", private_key:"", certificate_path:$c, private_key_path:$k}')
  agh /tls/configure "$body"
  sleep 3
}

test_dns() {
  info "Mengetes DNS-over-TLS"
  local ans host=$DOMAIN
  [[ $MODE == 1 ]] || host=${CLIENT_IDS[0]}.$DOMAIN
  ans=$(kdig +short +tls-ca +tls-host="$host" @127.0.0.1 example.com A 2>&1 || true)
  if grep -qE '^[0-9]+\.[0-9]+\.' <<<"$ans"; then
    echo "Berhasil."
  else
    warn "Tes gagal. Cek: journalctl -u AdGuardHome -n 50"
  fi
}

show_result() {
  local id web=$DOMAIN
  [[ $HTTPS_PORT == 443 ]] || web=$DOMAIN:$HTTPS_PORT
  {
    echo "SERVER DNS: $DOMAIN"
    echo "Panel admin: https://$web (user: $ADMIN_USER)"
    if [[ $MODE == 1 ]]; then
      echo
      echo "[publik, bisa dibagikan]"
      echo "  Android (DNS Pribadi) : $DOMAIN"
      echo "  Windows/browser (DoH) : https://$web/dns-query"
      echo "  iPhone (buka di Safari): https://$web/apple/doh.mobileconfig?host=$web"
    fi
    for id in "${CLIENT_IDS[@]}"; do
      echo
      echo "[$id]"
      echo "  Android (DNS Pribadi) : $id.$DOMAIN"
      echo "  Windows/browser (DoH) : https://$web/dns-query/$id"
      echo "  iPhone (buka di Safari): https://$web/apple/doh.mobileconfig?host=$web&client_id=$id"
    done
  } >"$INFO"
  info "Selesai"
  cat "$INFO"
  echo
  echo "Catatan ini tersimpan di $INFO"
  warn "Kalau panel VPS punya firewall sendiri, buka $HTTPS_PORT/tcp, 853/tcp, dan 853/udp di sana."
}

main() {
  check_system
  ask_input
  choose_ports
  install_packages
  setup_firewall
  setup_dns_records
  setup_certificate
  free_port_53
  install_agh
  configure_agh
  test_dns
  show_result
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
