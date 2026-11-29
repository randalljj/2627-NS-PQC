#!/usr/bin/env bash
# interop-kali.sh - interoperability matrix: several TLS clients against three
# servers with different key-exchange policies. Run on Kali as your normal user.
#
# Before running:
#   1. On Fedora: sudo ./interop-servers-fedora.sh start
#   2. On Kali:   sudo -v     (the legacy client runs in Docker with sudo)
#
# Usage:  ./interop-kali.sh [-n runs] [-L]
#   -n  runs per client/server pair (default 5)
#   -L  leave out the legacy client (if Docker is not available)
#
# Servers (on Fedora, 172.16.10.1):
#   default    port 4433  OpenSSL 4.0 default groups (prefers X25519MLKEM768)
#   pq-only    port 4434  X25519MLKEM768 only
#   classical  port 4435  x25519 only (no post-quantum support)
# Clients (on Kali):
#   ossl-classical   openssl s_client 3.6 -groups x25519
#   ossl-pq-only     openssl s_client 3.6 -groups X25519MLKEM768
#   ossl-default     openssl s_client 3.6, default groups (hybrid + X25519 key shares)
#   ossl-pq-share    openssl s_client 3.6 -groups '*X25519MLKEM768:x25519': supports
#                    both, but sends a key share for the hybrid group only
#   curl             system curl (uses OpenSSL 3.6 defaults)
#   legacy-ossl30    openssl s_client 3.0 from Debian 12 in Docker: no ML-KEM at all
#
# For every handshake: capture, then from the capture read the negotiated group
# (ServerHello key_share), whether a HelloRetryRequest happened (two
# ClientHellos), any TLS alert, the first ClientHello size, and the time from the
# first ClientHello to the final ServerHello.
# Output: ~/pq-lab/results/interop-<time>.csv (+ .meta.txt), captures in
# ~/pq-lab/captures/interop-<time>/.
set -euo pipefail
export LC_ALL=C

SERVER_IP="172.16.10.1"
LAB_IP="172.16.10.2"
RUNS=5
LEGACY=1
LEGACY_IMAGE="pqlab-legacy-ossl30"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
while getopts "n:Lh" opt; do
  case $opt in
    n) RUNS=$OPTARG ;;
    L) LEGACY=0 ;;
    *) usage; exit 0 ;;
  esac
done
[[ $RUNS =~ ^[0-9]+$ && $RUNS -ge 1 ]] || { echo "runs must be a positive number" >&2; exit 1; }

die() { echo "ERROR: $*" >&2; exit 1; }

SERVERS=("default|4433" "pq-only|4434" "classical|4435")
CLIENTS=(ossl-classical ossl-pq-only ossl-default ossl-pq-share curl)
[[ $LEGACY -eq 1 ]] && CLIENTS+=(legacy-ossl30)

for tool in openssl curl dumpcap tshark; do
  command -v "$tool" >/dev/null || die "$tool not found"
done
LAB_IF=$(ip -br -4 addr show | awk -v ip="$LAB_IP" \
  '{ sub(/@.*/, "", $1); for (i = 3; i <= NF; i++) if ($i ~ "^" ip "/") print $1 }')
[[ -n $LAB_IF ]] || die "no interface has $LAB_IP (is pq-lab up?)"

for entry in "${SERVERS[@]}"; do
  IFS='|' read -r sname sport <<<"$entry"
  timeout 3 bash -c "exec 3<>/dev/tcp/$SERVER_IP/$sport" 2>/dev/null \
    || die "server '$sname' on $SERVER_IP:$sport not reachable; run 'sudo ./interop-servers-fedora.sh start' on Fedora"
done

# Legacy client: OpenSSL 3.0 from Debian 12, built once into a small Docker image.
if [[ $LEGACY -eq 1 ]]; then
  command -v docker >/dev/null \
    || die "docker not found: install it (sudo apt install -y --no-upgrade docker.io && sudo systemctl enable --now docker) or use -L"
  sudo -n true 2>/dev/null || die "run 'sudo -v' first (the legacy client uses sudo docker)"
  if ! sudo -n docker image inspect "$LEGACY_IMAGE" >/dev/null 2>&1; then
    echo "Building the legacy client image (needs internet through NAT, once)..."
    printf '%s\n' 'FROM debian:bookworm-slim' \
      'RUN apt-get update && apt-get install -y --no-install-recommends openssl && rm -rf /var/lib/apt/lists/*' \
      | sudo -n docker build -q -t "$LEGACY_IMAGE" - >/dev/null || die "docker build failed"
  fi
fi

STAMP=$(date +%Y%m%d-%H%M%S)
CAP_DIR="$HOME/pq-lab/captures/interop-$STAMP"
RES_DIR="$HOME/pq-lab/results"
CSV="$RES_DIR/interop-$STAMP.csv"
META="$RES_DIR/interop-$STAMP.meta.txt"
mkdir -p "$CAP_DIR" "$RES_DIR"

{
  echo "started:   $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
  echo "runs/pair: $RUNS"
  echo "client:    $(hostname), $(uname -r)"
  echo "openssl:   $(openssl version)"
  echo "curl:      $(curl -V | head -1)"
  if [[ $LEGACY -eq 1 ]]; then
    echo "legacy:    $(sudo -n docker run --rm "$LEGACY_IMAGE" openssl version) (Docker image $LEGACY_IMAGE, debian:bookworm-slim)"
  fi
  echo "servers:   $SERVER_IP default:4433 pq-only:4434 classical:4435 (see interop-servers.txt on Fedora)"
} > "$META"

echo "client,server,run,ok,group,hrr,alert,ch_bytes,ch_to_sh_ms,client_ms,pcap" > "$CSV"

CAP_PID=""
cleanup() { [[ -n $CAP_PID ]] && kill -INT "$CAP_PID" 2>/dev/null; true; }
trap cleanup EXIT

start_capture() {  # file port
  dumpcap -q -i "$LAB_IF" -f "host $SERVER_IP and tcp port $2" -w "$1" >/dev/null 2>&1 &
  CAP_PID=$!
  for _ in $(seq 1 50); do [[ -s $1 ]] && break; sleep 0.1; done
  sleep 0.3
}
stop_capture() {
  sleep 0.7
  kill -INT "$CAP_PID" 2>/dev/null || true
  wait "$CAP_PID" 2>/dev/null || true
  CAP_PID=""
}

# Runs one client against one server; prints "ok|message".
run_client() {  # client port
  local client=$1 port=$2 out code
  case $client in
    ossl-classical) out=$(timeout 15 openssl s_client -connect "$SERVER_IP:$port" -tls1_3 -groups x25519 -brief </dev/null 2>&1) || true ;;
    ossl-pq-only)   out=$(timeout 15 openssl s_client -connect "$SERVER_IP:$port" -tls1_3 -groups X25519MLKEM768 -brief </dev/null 2>&1) || true ;;
    ossl-default)   out=$(timeout 15 openssl s_client -connect "$SERVER_IP:$port" -tls1_3 -brief </dev/null 2>&1) || true ;;
    ossl-pq-share)  out=$(timeout 15 openssl s_client -connect "$SERVER_IP:$port" -tls1_3 -groups '*X25519MLKEM768:x25519' -brief </dev/null 2>&1) || true ;;
    curl)
      code=$(curl -sk --tlsv1.3 --max-time 15 -o /dev/null -w '%{http_code}' "https://$SERVER_IP:$port/" 2>/dev/null) || true
      if [[ $code == 200 ]]; then echo "1|"; else echo "0|curl http_code ${code:-none}"; fi
      return ;;
    legacy-ossl30)
      out=$(timeout 20 sudo -n docker run --rm --network host "$LEGACY_IMAGE" \
              openssl s_client -connect "$SERVER_IP:$port" -tls1_3 -brief </dev/null 2>&1) || true ;;
  esac
  if grep -q 'CONNECTION ESTABLISHED' <<<"$out"; then
    echo "1|"
  else
    echo "0|$(grep -m1 -iE 'error|alert|fail|refused|no suitable' <<<"$out" | tr -d ',|' | cut -c1-80)"
  fi
}

group_name() {
  case $1 in
    29) echo x25519 ;; 23) echo secp256r1 ;; 24) echo secp384r1 ;; 25) echo secp521r1 ;; 30) echo x448 ;;
    4587) echo SecP256r1MLKEM768 ;; 4588) echo X25519MLKEM768 ;; 4589) echo SecP384r1MLKEM1024 ;;
    "") echo NA ;; *) echo "group-$1" ;;
  esac
}
alert_name() {
  case $1 in
    40) echo handshake_failure ;; 47) echo illegal_parameter ;; 70) echo protocol_version ;;
    71) echo insufficient_security ;; 80) echo internal_error ;; 109) echo missing_extension ;;
    "") echo none ;; *) echo "alert-$1" ;;
  esac
}

# Reads the capture: final group, HRR, alert, first ClientHello size, CH -> last SH time.
analyse() {  # pcap -> "group_number|hrr|alert_number|ch_bytes|ch_to_sh_ms"
  { tshark -r "$1" -Y "ip" -T fields -E separator=/t -E occurrence=f \
      -e frame.time_epoch -e ip.src -e tcp.len -e tcp.seq -e tls.handshake.type \
      -e tls.handshake.extensions_key_share_group -e tls.alert_message.desc 2>/dev/null || true; } \
  | awk -F'\t' -v C="$LAB_IP" -v S="$SERVER_IP" '
      {
        t = $1; src = $2; len = $3 + 0; seq = $4 + 0
        if ($7 != "" && alert == "") alert = $7
        if (src == C && $5 == "1") chs++
        if (src == S && $5 == "2") { tsh = t; grp = $6 }
        if (len == 0) next
        if (src == C && sd == "") {
          if (tch == "") tch = t
          if (seq + len > chend) chend = seq + len
        }
        if (src == S && sd == "") sd = t
      }
      END {
        ms = (tch == "" || tsh == "") ? "NA" : sprintf("%.3f", (tsh - tch) * 1000)
        printf "%s|%s|%s|%d|%s\n", grp, (chs >= 2 ? "yes" : "no"), alert, (chend > 0 ? chend - 1 : 0), ms
      }'
}

TOTAL=$((RUNS * ${#CLIENTS[@]} * ${#SERVERS[@]}))
DONE=0
echo "Interoperability: ${#CLIENTS[@]} clients x ${#SERVERS[@]} servers x $RUNS runs = $TOTAL handshakes"
echo "CSV: $CSV"

for run in $(seq 1 "$RUNS"); do
  for client in "${CLIENTS[@]}"; do
    for entry in "${SERVERS[@]}"; do
      IFS='|' read -r sname sport <<<"$entry"
      base=$(printf '%s--%s-r%03d' "$client" "$sname" "$run")
      pcap="$CAP_DIR/$base.pcapng"
      start_capture "$pcap" "$sport"
      t0=$(date +%s.%N)
      IFS='|' read -r ok msg <<<"$(run_client "$client" "$sport")"
      t1=$(date +%s.%N)
      stop_capture
      # Reset only leftover connections to this test port (never SSH or anything else).
      if [[ $LEGACY -eq 1 ]]; then sudo -n ss -K dst "$SERVER_IP" dport = ":$sport" >/dev/null 2>&1 || true; fi
      client_ms=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.3f", (b - a) * 1000 }')
      IFS='|' read -r gnum hrr anum chb shms <<<"$(analyse "$pcap")"
      [[ $gnum =~ ^0x ]] && gnum=$((gnum))
      [[ $anum =~ ^0x ]] && anum=$((anum))
      gname=$(group_name "$gnum")
      aname=$(alert_name "$anum")
      echo "$client,$sname,$run,$ok,$gname,$hrr,$aname,$chb,$shms,$client_ms,$base.pcapng" >> "$CSV"
      [[ $ok == 1 || -z $msg ]] || echo "$client,$sname,$run: $msg" >> "$META"
      DONE=$((DONE + 1))
      printf '\r  %d/%d  (%s -> %s)            ' "$DONE" "$TOTAL" "$client" "$sname"
    done
  done
done
echo
echo "finished:  $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$META"

echo
echo "Result per client and server (ok runs / runs, negotiated group, HelloRetryRequest, alert):"
awk -F, 'NR > 1 {
    k = $1 SUBSEP $2; n[k]++; ok[k] += $4
    if (!(k in seen)) { seen[k] = 1; g[k] = $5; h[k] = $6; a[k] = $7 }
    else {
      if (g[k] != $5) g[k] = "mixed"
      if (h[k] != $6) h[k] = "mixed"
      if (a[k] != $7) a[k] = "mixed"
    }
    if (!($1 in seenc)) { seenc[$1] = 1; cl[++nc] = $1 }
    if (!($2 in seens)) { seens[$2] = 1; sv[++ns] = $2 }
  }
  END {
    printf "  %-16s", "client \\ server"
    for (j = 1; j <= ns; j++) printf " | %-36s", sv[j]
    printf "\n"
    for (i = 1; i <= nc; i++) {
      printf "  %-16s", cl[i]
      for (j = 1; j <= ns; j++) {
        k = cl[i] SUBSEP sv[j]
        cell = sprintf("%d/%d %s%s%s", ok[k], n[k], g[k], (h[k] == "yes" ? " HRR" : ""), (a[k] != "none" ? " " a[k] : ""))
        printf " | %-36s", cell
      }
      printf "\n"
    }
  }' "$CSV"
echo
echo "Files: $CSV, $META"
