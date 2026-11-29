#!/usr/bin/env bash
# interop-servers-fedora.sh - three TLS 1.3 test servers with different key-exchange
# policies, for the interoperability test. Run on Fedora with sudo.
#
#   port 4433  default    OpenSSL's default groups: prefers X25519MLKEM768, also accepts x25519
#   port 4434  pq-only    -groups X25519MLKEM768: a migrated server, no classical fallback
#   port 4435  classical  -groups x25519: a server without post-quantum support
#
# Usage: sudo ./interop-servers-fedora.sh start | stop | status
#
# Ports 4434-4435 are opened in firewalld zone "internal" until the next reboot or
# "stop" (runtime only). Servers run as your normal user, with -num_tickets 0, and
# log to ~/pq-lab/results/interop-server-<name>.log. Stop any other s_server on
# port 4433 first.
set -euo pipefail

STATE=/run/pq-interop
ZONE=internal
SERVERS=(
  "default|4433|"
  "pq-only|4434|-groups X25519MLKEM768"
  "classical|4435|-groups x25519"
)

die() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"
user=${SUDO_USER:-}
[[ -n $user && $user != root ]] || die "run with sudo from your normal account"
home=$(getent passwd "$user" | cut -d: -f6)
cert=$home/pq-lab/certs/server.crt
key=$home/pq-lab/certs/server.key
logdir=$home/pq-lab/results

stop_all() {
  for entry in "${SERVERS[@]}"; do
    IFS='|' read -r name _ _ <<<"$entry"
    if [[ -f $STATE/$name.pid ]]; then
      kill "$(cat "$STATE/$name.pid")" 2>/dev/null || true
      rm -f "$STATE/$name.pid"
    fi
  done
}

status() {
  for entry in "${SERVERS[@]}"; do
    IFS='|' read -r name port opts <<<"$entry"
    state="stopped"
    if [[ -f $STATE/$name.pid ]] && kill -0 "$(cat "$STATE/$name.pid")" 2>/dev/null; then
      state="running (pid $(cat "$STATE/$name.pid"))"
    fi
    printf '  %-10s port %s  %-28s %s\n' "$name" "$port" "${opts:-(default groups)}" "$state"
  done
}

case ${1:-status} in
  start)
    [[ -f $cert && -f $key ]] || die "no certificate at $cert (README section 7)"
    stop_all
    if ss -ltn 'sport = :4433' | grep -q LISTEN; then
      die "something already listens on port 4433; stop the other s_server first (Ctrl+C in its window)"
    fi
    mkdir -p "$STATE"
    if systemctl is-active --quiet firewalld 2>/dev/null; then
      firewall-cmd -q --zone="$ZONE" --add-port=4434-4435/tcp
    fi
    for entry in "${SERVERS[@]}"; do
      IFS='|' read -r name port opts <<<"$entry"
      read -ra gopts <<<"$opts"
      log=$logdir/interop-server-$name.log
      runuser -u "$user" -- touch "$log"
      setsid runuser -u "$user" -- openssl s_server -accept "$port" -tls1_3 -www -num_tickets 0 \
        "${gopts[@]}" -cert "$cert" -key "$key" >"$log" 2>&1 </dev/null &
      echo $! > "$STATE/$name.pid"
    done
    sleep 1
    for entry in "${SERVERS[@]}"; do
      IFS='|' read -r name _ _ <<<"$entry"
      kill -0 "$(cat "$STATE/$name.pid")" 2>/dev/null \
        || { tail -5 "$logdir/interop-server-$name.log" >&2; die "server '$name' did not start"; }
    done
    {
      echo "interop servers started $(date -u '+%Y-%m-%d %H:%M:%S UTC') on $(hostname)"
      echo "openssl: $(openssl version)"
      echo "crypto policy: $(update-crypto-policies --show 2>/dev/null || echo n/a)"
      status
    } | tee "$logdir/interop-servers.txt"
    ;;
  stop)
    stop_all
    if systemctl is-active --quiet firewalld 2>/dev/null; then
      firewall-cmd -q --zone="$ZONE" --remove-port=4434-4435/tcp 2>/dev/null || true
    fi
    rm -rf "$STATE"
    echo "interop servers stopped; ports 4434-4435 closed"
    ;;
  status)
    status
    ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
