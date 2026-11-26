#!/usr/bin/env bash
# measure-kali.sh - repeated TLS 1.3 handshake measurements from the Kali client.
#
# Before running:
#   1. On Fedora (an SSH session from Kali is fine), start the test server and
#      leave it running. -num_tickets 0 stops the post-handshake tickets:
#        openssl s_server -accept 4433 -tls1_3 -www -num_tickets 0 \
#          -cert ~/pq-lab/certs/server.crt -key ~/pq-lab/certs/server.key
#   2. Optionally set a network condition with lab-conditions.sh (MTU, delay,
#      loss, PMTU discovery). Default: MTU 1500, no delay or loss.
#
# Usage:  ./measure-kali.sh [-n runs] [-l label]
#   -n  runs per configuration (default 30)
#   -l  name for this condition, used in file names and the CSV (default baseline),
#       e.g. -l mtu1280 or -l delay50-loss1
#
# Client configurations, interleaved in a random order each round so slow drift
# in the VMs affects all of them equally:
#   classical       -groups x25519
#   hybrid-only     -groups X25519MLKEM768
#   hybrid-default  no -groups (OpenSSL's default list; hybrid is negotiated)
#
# Each run captures the lab interface (TLS port, ICMP and any IP fragments), does
# one handshake with a key log, and extracts one CSV row. Output:
#   ~/pq-lab/results/measure-<label>-<time>.csv        one row per handshake
#   ~/pq-lab/results/measure-<label>-<time>.meta.txt   versions and conditions
#   ~/pq-lab/captures/<label>-<time>/                  one pcapng per handshake
#   ~/pq-lab/keys/<label>-<time>/                      one key log per handshake
#
# CSV columns:
#   ch_bytes, ch_segs   ClientHello: TCP payload bytes and TCP segments
#   sf_bytes, sf_segs   server's first flight (ServerHello ... Finished)
#   rtt_ms              SYN to SYN/ACK, as seen by the client
#   hs_ms               ClientHello sent to client Finished sent (one TLS round trip
#                       plus processing on both sides)
#   conn_ms             SYN sent to client Finished sent
#   retrans             TCP retransmissions in the capture
#   ip_frags            IP fragments (packets with MF set or a fragment offset)
#   icmp_unreach        ICMP destination unreachable, e.g. "fragmentation needed"
#   max_ip_len          largest IP packet seen
#   client_df           Don't Fragment bit on the client's first ClientHello packet
# Byte and segment counts leave out retransmitted copies.
set -euo pipefail
export LC_ALL=C

SERVER_IP="172.16.10.1"
SERVER_PORT="4433"
LAB_IP="172.16.10.2"
RUNS=30
LABEL="baseline"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

while getopts "n:l:h" opt; do
  case $opt in
    n) RUNS=$OPTARG ;;
    l) LABEL=$OPTARG ;;
    *) usage; exit 0 ;;
  esac
done
[[ $RUNS =~ ^[0-9]+$ && $RUNS -ge 1 ]] || { echo "runs must be a positive number" >&2; exit 1; }
[[ $LABEL =~ ^[A-Za-z0-9._-]+$ ]] || { echo "label may only use letters, digits, . _ -" >&2; exit 1; }

# name | s_client group options | group that must be negotiated
CONFIGS=(
  "classical|-groups x25519|X25519"
  "hybrid-only|-groups X25519MLKEM768|X25519MLKEM768"
  "hybrid-default||X25519MLKEM768"
)

die() { echo "ERROR: $*" >&2; exit 1; }

for tool in openssl dumpcap tshark shuf; do
  command -v "$tool" >/dev/null || die "$tool not found (run setup-kali.sh)"
done
id -nG | grep -qw wireshark || die "not in the wireshark group yet; log out and back in"

LAB_IF=$(ip -br -4 addr show | awk -v ip="$LAB_IP" \
  '{ sub(/@.*/, "", $1); for (i = 3; i <= NF; i++) if ($i ~ "^" ip "/") print $1 }')
[[ -n $LAB_IF ]] || die "no interface has $LAB_IP (is pq-lab up?)"
MTU=$(cat "/sys/class/net/$LAB_IF/mtu")

timeout 3 bash -c "exec 3<>/dev/tcp/$SERVER_IP/$SERVER_PORT" 2>/dev/null \
  || die "nothing is listening on $SERVER_IP:$SERVER_PORT; start s_server on Fedora first"

STAMP=$(date +%Y%m%d-%H%M%S)
NAME="$LABEL-$STAMP"
CAP_DIR="$HOME/pq-lab/captures/$NAME"
KEY_DIR="$HOME/pq-lab/keys/$NAME"
RES_DIR="$HOME/pq-lab/results"
CSV="$RES_DIR/measure-$NAME.csv"
META="$RES_DIR/measure-$NAME.meta.txt"
mkdir -p "$CAP_DIR" "$RES_DIR"
install -d -m 700 "$KEY_DIR"

{
  echo "label:        $LABEL"
  echo "started:      $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
  echo "runs/config:  $RUNS"
  echo "client:       $(hostname), $(uname -r)"
  echo "openssl:      $(openssl version)"
  echo "tshark:       $(tshark --version | head -1)"
  echo "server:       $SERVER_IP:$SERVER_PORT"
  echo "lab iface:    $LAB_IF, MTU $MTU"
  echo "pmtu disc:    net.ipv4.ip_no_pmtu_disc=$(sysctl -n net.ipv4.ip_no_pmtu_disc) (0 = on, DF set)"
  echo "client qdisc: $(tc qdisc show dev "$LAB_IF" | head -1)"
  echo "offloads:"
  ethtool -k "$LAB_IF" 2>/dev/null \
    | grep -E '^(tcp-segmentation|generic-segmentation|generic-receive)-offload:' | sed 's/^/  /' || true
  echo "note: record the server's MTU, qdisc and PMTU setting too (sudo ./lab-conditions.sh show on Fedora)"
} > "$META"

echo "label,config,run,negotiated_group,ok,mtu,ch_bytes,ch_segs,sf_bytes,sf_segs,rtt_ms,hs_ms,conn_ms,retrans,ip_frags,icmp_unreach,max_ip_len,client_df,pcap" > "$CSV"

CAP_PID=""
cleanup() { [[ -n $CAP_PID ]] && kill -INT "$CAP_PID" 2>/dev/null; true; }
trap cleanup EXIT

# Capture the TLS port, ICMP (e.g. "fragmentation needed") and every IP fragment.
# Non-first fragments carry no TCP header, so "tcp port" alone would miss them.
CAP_FILTER="host $SERVER_IP and (tcp port $SERVER_PORT or icmp or (ip[6:2] & 0x3fff != 0))"

start_capture() {
  dumpcap -q -i "$LAB_IF" -f "$CAP_FILTER" -w "$1" >/dev/null 2>&1 &
  CAP_PID=$!
  for _ in $(seq 1 50); do
    [[ -s $1 ]] && break
    sleep 0.1
  done
  sleep 0.3
}

stop_capture() {
  sleep 1   # let the connection close and any late packets arrive
  kill -INT "$CAP_PID" 2>/dev/null || true
  wait "$CAP_PID" 2>/dev/null || true
  CAP_PID=""
}

# One line of metrics from a capture, in CSV column order (ch_bytes ... client_df).
analyse() {  # pcap keylog
  local pcap=$1 keys=$2 retrans
  retrans=$({ tshark -r "$pcap" -Y "tcp.analysis.retransmission" -T fields \
                -e frame.number 2>/dev/null || true; } | paste -sd' ' -)
  { tshark -r "$pcap" -o tls.keylog_file:"$keys" -Y "ip" -T fields \
      -E separator=/t -E occurrence=f \
      -e frame.number -e frame.time_epoch -e ip.src -e ip.len -e ip.flags.df \
      -e ip.flags.mf -e ip.frag_offset -e tcp.flags.syn -e tcp.flags.ack \
      -e tcp.len -e tls.handshake.type -e icmp.type 2>/dev/null || true; } \
  | awk -F'\t' -v C="$LAB_IP" -v S="$SERVER_IP" -v rt="$retrans" '
      function yes(x) { return x == "1" || x == "True" || x == "true" }
      function ms(a, b) { return (a == "" || b == "") ? "NA" : sprintf("%.3f", (b - a) * 1000) }
      BEGIN { n = split(rt, r, " "); for (i = 1; i <= n; i++) isre[r[i]] = 1; phase = 0 }
      {
        f = $1; t = $2; src = $3; iplen = $4 + 0; len = $10 + 0
        if (iplen > maxip) maxip = iplen
        if (yes($6) || ($7 + 0) > 0) frags++
        if ($12 != "") { if ($12 == "3") icmp++; next }   # ICMP quotes a packet; skip it
        if (yes($8) && !yes($9) && src == C && tsyn == "") tsyn = t
        if (yes($8) && yes($9) && src == S && tsynack == "") tsynack = t
        if (src == C && $11 == "20" && tfin == "") tfin = t
        if (len == 0 || (f in isre)) next
        if (src == C && phase <= 1) {
          if (phase == 0) { tch = t; df = yes($5) ? 1 : 0 }
          phase = 1; chb += len; chs++
        } else if (src == S && (phase == 1 || phase == 2)) {
          phase = 2; sfb += len; sfs++
        } else if (src == C && phase == 2) {
          phase = 3
        }
      }
      END {
        printf "%d,%d,%d,%d,%s,%s,%s,%d,%d,%d,%d,%s\n",
          chb, chs, sfb, sfs, ms(tsyn, tsynack), ms(tch, tfin), ms(tsyn, tfin),
          n, frags, icmp, maxip, (df == "" ? "NA" : df)
      }'
}

TOTAL=$((RUNS * ${#CONFIGS[@]}))
DONE=0
FAILED=0
echo "Measuring '$LABEL': $RUNS runs x ${#CONFIGS[@]} configurations on $LAB_IF (MTU $MTU)"
echo "CSV: $CSV"

for run in $(seq 1 "$RUNS"); do
  for idx in $(seq 0 $((${#CONFIGS[@]} - 1)) | shuf); do
    IFS='|' read -r cname copts cexpect <<<"${CONFIGS[$idx]}"
    read -ra gopts <<<"$copts"
    base=$(printf '%s-r%03d' "$cname" "$run")
    pcap="$CAP_DIR/$base.pcapng"
    keys="$KEY_DIR/$base.keys"

    start_capture "$pcap"
    out=$(timeout 30 openssl s_client -connect "$SERVER_IP:$SERVER_PORT" -tls1_3 \
            "${gopts[@]}" -keylogfile "$keys" -brief </dev/null 2>&1) || true
    stop_capture

    group=$(sed -nE 's/^Negotiated TLS1\.3 group: ([^ ]+).*/\1/p; s/^(Peer|Server) Temp Key: ([^,]+),.*/\2/p' \
              <<<"$out" | head -1)
    if grep -q 'CONNECTION ESTABLISHED' <<<"$out" && [[ ${group,,} == "${cexpect,,}" ]]; then
      ok=1
    else
      ok=0
      FAILED=$((FAILED + 1))
    fi
    metrics=$(analyse "$pcap" "$keys")
    echo "$LABEL,$cname,$run,${group:-NA},$ok,$MTU,$metrics,$base.pcapng" >> "$CSV"

    DONE=$((DONE + 1))
    printf '\r  %d/%d  (%s run %d)          ' "$DONE" "$TOTAL" "$cname" "$run"
    sleep 0.2
  done
done
echo
echo "finished:     $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$META"

echo
echo "Summary (min / mean / max; sizes should not vary except under loss):"
awk -F, 'NR > 1 && $5 == 1 {
    c = $2; n[c]++
    for (k = 7; k <= 13; k++) {
      if ($k == "NA") continue
      v = $k + 0; s[c, k] += v; cnt[c, k]++
      if (!((c, k) in lo) || v < lo[c, k]) lo[c, k] = v
      if (!((c, k) in hi) || v > hi[c, k]) hi[c, k] = v
    }
  }
  END {
    split("ch_bytes ch_segs sf_bytes sf_segs rtt_ms hs_ms conn_ms", name, " ")
    for (c in n) {
      printf "  %s (%d ok)\n", c, n[c]
      for (k = 7; k <= 13; k++)
        if (cnt[c, k]) printf "    %-9s %10.2f / %10.2f / %10.2f\n", name[k - 6], lo[c, k], s[c, k] / cnt[c, k], hi[c, k]
    }
  }' "$CSV"
[[ $FAILED -eq 0 ]] || echo "WARNING: $FAILED handshake(s) failed or negotiated the wrong group (ok=0 in the CSV)"
echo "Files: $CSV, $META"
