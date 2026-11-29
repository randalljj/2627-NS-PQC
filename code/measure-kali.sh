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
#      Put delay on FEDORA, not Kali: the capture on Kali sees packets after Kali's
#      own netem queue, so delay added on Kali is invisible in rtt_ms and only
#      partly visible in hs_ms. Loss can go on either VM (one direction each);
#      run the two directions as separate series.
#
# Usage:  ./measure-kali.sh [-n runs] [-l label] [-s server] [-F] [-P] [-C cafile]
#         ./measure-kali.sh -R <results csv>
#   -n  runs per configuration (default 30)
#   -l  name for this condition, used in file names and the CSV (default baseline),
#       e.g. -l mtu1280 or -l delay50-loss1
#   -s  server address (default 172.16.10.1; 10.99.2.2 is the server behind the
#       router from router-fedora.sh)
#   -F  forget the learned path MTU before every handshake (sudo ip route flush
#       cache), so each one starts without it, as a first contact would. Also
#       resets any connection to the server's TLS port left over from a failed
#       handshake (sudo ss -K), because s_server serves one connection at a time and a stuck
#       one would block the next handshakes. Needs a cached sudo password: run
#       "sudo -v" just before.
#   -P  measure RESUMED handshakes: before each measured handshake, an unmeasured
#       full handshake saves a session ticket (-sess_out); the measured one
#       resumes it (-sess_in). The server must send tickets, so start s_server
#       WITHOUT -num_tickets 0. A run only counts as ok if s_client reports
#       "Reused". TLS 1.3 resumption still does a key exchange (psk_dhe_ke), so
#       the group is negotiated as in a full handshake.
#   -C  verify the server's certificate chain against this root certificate
#       (-CAfile, -verify_return_error, host name pq-server), so client_ms includes
#       chain validation and a chain that does not verify counts as ok=0. Used for
#       the certificate experiments (certs-fedora.sh); without -C, s_client does not
#       check the certificate, as in all earlier series.
#   -R  re-analyse an earlier run from its saved captures and key logs, using the
#       current analysis code. Writes <csv name>.reanalysed.csv next to it; no
#       network or server needed. Works on CSVs from older versions of this script.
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
#                       Both are counted from TCP sequence numbers, so they stay
#                       correct when a segment was lost and resent.
#   rtt_ms              first SYN to first SYN/ACK (a lost SYN adds ~1 s)
#   hs_ms               first ClientHello segment on the wire to client Finished
#                       (one TLS round trip plus processing on both sides)
#   conn_ms             first SYN to client Finished
#   retrans             TCP retransmissions in the capture
#   ip_frags            IP fragments (packets with MF set or a fragment offset)
#   icmp_unreach        ICMP destination unreachable received, e.g. "fragmentation
#                       needed" from a router
#   max_ip_len          largest IP packet seen
#   client_df           Don't Fragment bit on the client's first ClientHello packet
#   client_ms           wall-clock time of the whole s_client run (start, connect,
#                       handshake, close): includes ~ms of process start-up, but
#                       also any loss the capture cannot see
# Limits: a packet dropped by netem on Kali never reaches the capture, so a lost
# client packet shows only as its resend (retrans may undercount it, and hs_ms
# can start late). conn_ms and client_ms still include the full delay.
set -euo pipefail
export LC_ALL=C

SERVER_IP="172.16.10.1"
SERVER_PORT="4433"
LAB_IP="172.16.10.2"
RUNS=30
LABEL="baseline"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

REANALYSE=""
FLUSH=0
RESUME=0
CAFILE=""
while getopts "n:l:s:FPC:R:h" opt; do
  case $opt in
    n) RUNS=$OPTARG ;;
    l) LABEL=$OPTARG ;;
    s) SERVER_IP=$OPTARG ;;
    F) FLUSH=1 ;;
    P) RESUME=1 ;;
    C) CAFILE=$OPTARG ;;
    R) REANALYSE=$OPTARG ;;
    *) usage; exit 0 ;;
  esac
done
[[ $RUNS =~ ^[0-9]+$ && $RUNS -ge 1 ]] || { echo "runs must be a positive number" >&2; exit 1; }
[[ $LABEL =~ ^[A-Za-z0-9._-]+$ ]] || { echo "label may only use letters, digits, . _ -" >&2; exit 1; }
vopts=()
if [[ -n $CAFILE ]]; then
  [[ -f $CAFILE ]] || { echo "no root certificate at $CAFILE" >&2; exit 1; }
  vopts=(-CAfile "$CAFILE" -verify_return_error -verify_hostname pq-server)
fi
[[ $SERVER_IP =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "server must be an IPv4 address" >&2; exit 1; }

# name | s_client group options | group that must be negotiated
CONFIGS=(
  "classical|-groups x25519|X25519"
  "hybrid-only|-groups X25519MLKEM768|X25519MLKEM768"
  "hybrid-default||X25519MLKEM768"
)

die() { echo "ERROR: $*" >&2; exit 1; }

# One line of metrics from a capture, in CSV column order (ch_bytes ... client_df).
analyse() {  # pcap keylog
  local pcap=$1 keys=$2 retrans
  retrans=$({ tshark -r "$pcap" -Y "tcp.analysis.retransmission" -T fields \
                -e frame.number 2>/dev/null || true; } | paste -sd' ' -)
  # Out-of-order reassembly lets Wireshark decrypt a flight whose first segment was
  # lost and resent after the second one arrived.
  { tshark -r "$pcap" -o tls.keylog_file:"$keys" -o tcp.reassemble_out_of_order:TRUE \
      -Y "ip" -T fields \
      -E separator=/t -E occurrence=f \
      -e frame.number -e frame.time_epoch -e ip.src -e ip.len -e ip.flags.df \
      -e ip.flags.mf -e ip.frag_offset -e tcp.flags.syn -e tcp.flags.ack \
      -e tcp.len -e tls.handshake.type -e icmp.type -e tcp.seq 2>/dev/null || true; } \
  | awk -F'\t' -v C="$LAB_IP" -v S="$SERVER_IP" -v rt="$retrans" '
      function yes(x) { return x == "1" || x == "True" || x == "true" }
      function ms(a, b) { return (a == "" || b == "") ? "NA" : sprintf("%.3f", (b - a) * 1000) }
      BEGIN { n = split(rt, r, " ") }
      {
        t = $2; src = $3; iplen = $4 + 0; len = $10 + 0; seq = $13 + 0
        if (iplen > maxip) maxip = iplen
        if (yes($6) || ($7 + 0) > 0) frags++
        if ($12 != "") { if ($12 == "3") icmp++; next }   # ICMP quotes a packet; skip it
        if (yes($8) && !yes($9) && src == C && tsyn == "") tsyn = t
        if (yes($8) && yes($9) && src == S && tsynack == "") tsynack = t
        if (src == C && $11 == "20" && tfin == "") tfin = t
        if (len == 0) next
        # ClientHello: client data before the first server data. Server flight:
        # server data before the client Finished. Resent copies have the same
        # sequence numbers, so bytes = highest end - 1 and segments = distinct starts.
        if (src == C && tsd == "") {
          if (tch == "") { tch = t; df = yes($5) ? 1 : 0 }
          if (seq + len > chend) chend = seq + len
          if (!(seq in cseen)) { cseen[seq] = 1; chs++ }
        } else if (src == C && tfin == "" && seq >= chend) {
          tfin = t   # not decrypted: the first client data after the ClientHello is CCS + Finished
        } else if (src == S && tfin == "") {
          if (tsd == "") tsd = t
          if (seq + len > sfend) sfend = seq + len
          if (!(seq in sseen)) { sseen[seq] = 1; sfs++ }
        }
      }
      END {
        printf "%d,%d,%d,%d,%s,%s,%s,%d,%d,%d,%d,%s\n",
          (chend > 0 ? chend - 1 : 0), chs, (sfend > 0 ? sfend - 1 : 0), sfs,
          ms(tsyn, tsynack), ms(tch, tfin), ms(tsyn, tfin),
          n, frags, icmp, maxip, (df == "" ? "NA" : df)
      }'
}

# min / mean / max per configuration for the main columns of a results CSV.
summarize() {  # csv
  echo
  echo "Summary (min / mean / max; sizes should not vary except under loss):"
  awk -F, 'NR > 1 && $5 == 1 {
      c = $2; n[c]++
      nk = split("7 8 9 10 11 12 13 14 19", ks, " ")
      for (j = 1; j <= nk; j++) {
        k = ks[j]
        if ($k == "NA" || $k == "") { na[c, k]++; continue }
        v = $k + 0; s[c, k] += v; cnt[c, k]++
        if (!((c, k) in lo) || v < lo[c, k]) lo[c, k] = v
        if (!((c, k) in hi) || v > hi[c, k]) hi[c, k] = v
      }
    }
    END {
      nk = split("7 8 9 10 11 12 13 14 19", ks, " ")
      split("ch_bytes ch_segs sf_bytes sf_segs rtt_ms hs_ms conn_ms retrans client_ms", name, " ")
      for (c in n) {
        printf "  %s (%d ok)\n", c, n[c]
        for (j = 1; j <= nk; j++) {
          k = ks[j]
          if (cnt[c, k]) printf "    %-9s %10.2f / %10.2f / %10.2f%s\n", name[j], lo[c, k],
            s[c, k] / cnt[c, k], hi[c, k], (na[c, k] ? sprintf("   (%d NA, not included)", na[c, k]) : "")
          else if (na[c, k]) printf "    %-9s all NA\n", name[j]
        }
      }
    }' "$1"
}

HEADER="label,config,run,negotiated_group,ok,mtu,ch_bytes,ch_segs,sf_bytes,sf_segs,rtt_ms,hs_ms,conn_ms,retrans,ip_frags,icmp_unreach,max_ip_len,client_df,client_ms,pcap"

# Re-analyse a saved run: recompute the capture columns, keep the rest.
reanalyse() {  # csv
  local csv=$1 name cdir kdir out line nf cms pcapname metrics
  [[ -f $csv ]] || die "no such file: $csv"
  name=$(basename "$csv" .csv)
  name=${name#measure-}
  cdir="$HOME/pq-lab/captures/$name"
  kdir="$HOME/pq-lab/keys/$name"
  [[ -d $cdir ]] || die "captures not found: $cdir"
  # Use the server address the run was recorded with (e.g. 10.99.2.2 behind the router).
  local meta="${csv%.csv}.meta.txt" srv
  meta=${meta%.reanalysed.meta.txt}
  if [[ -f $meta ]]; then
    srv=$(sed -nE 's/^server: +([0-9.]+):.*/\1/p' "$meta" | head -1)
    [[ -n $srv ]] && SERVER_IP=$srv
  fi
  out="${csv%.csv}.reanalysed.csv"
  echo "$HEADER" > "$out"
  echo "Re-analysing $(($(wc -l < "$csv") - 1)) handshakes from $cdir"
  while IFS= read -r line; do
    IFS=',' read -ra f <<<"$line"
    nf=${#f[@]}
    pcapname=${f[nf-1]}
    if (( nf >= 20 )); then cms=${f[18]}; else cms=NA; fi   # older CSVs had no client_ms
    metrics=$(analyse "$cdir/$pcapname" "$kdir/${pcapname%.pcapng}.keys")
    echo "${f[0]},${f[1]},${f[2]},${f[3]},${f[4]},${f[5]},$metrics,$cms,$pcapname" >> "$out"
  done < <(tail -n +2 "$csv")
  summarize "$out"
  echo "Written: $out"
}

if [[ -n $REANALYSE ]]; then
  command -v tshark >/dev/null || die "tshark not found"
  reanalyse "$REANALYSE"
  exit 0
fi

for tool in openssl dumpcap tshark shuf; do
  command -v "$tool" >/dev/null || die "$tool not found (run setup-kali.sh)"
done
id -nG | grep -qw wireshark || die "not in the wireshark group yet; log out and back in"

LAB_IF=$(ip -br -4 addr show | awk -v ip="$LAB_IP" \
  '{ sub(/@.*/, "", $1); for (i = 3; i <= NF; i++) if ($i ~ "^" ip "/") print $1 }')
[[ -n $LAB_IF ]] || die "no interface has $LAB_IP (is pq-lab up?)"
MTU=$(cat "/sys/class/net/$LAB_IF/mtu")

timeout 3 bash -c "exec 3<>/dev/tcp/$SERVER_IP/$SERVER_PORT" 2>/dev/null \
  || die "cannot reach $SERVER_IP:$SERVER_PORT; is s_server running (and, for 10.99.2.2, the router up and the route added)?"
if [[ $FLUSH -eq 1 ]]; then
  sudo -n ip route flush cache 2>/dev/null || die "-F needs a cached sudo password: run 'sudo -v' first"
fi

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
  if [[ -n $CAFILE ]]; then
    echo "verify:       chain checked against $CAFILE ($(openssl x509 -in "$CAFILE" -noout -subject 2>/dev/null))"
  else
    echo "verify:       no (server certificate not checked)"
  fi
  echo "tshark:       $(tshark --version | head -1)"
  echo "server:       $SERVER_IP:$SERVER_PORT"
  echo "route:        $(ip route get "$SERVER_IP" | head -1)"
  echo "pmtu flush:   $([[ $FLUSH -eq 1 ]] && echo "before every handshake (-F)" || echo "no")"
  echo "handshake:    $([[ $RESUME -eq 1 ]] && echo "RESUMED (session ticket from a previous full handshake, -P)" || echo "full")"
  echo "lab iface:    $LAB_IF, MTU $MTU"
  echo "pmtu disc:    net.ipv4.ip_no_pmtu_disc=$(sysctl -n net.ipv4.ip_no_pmtu_disc) (0 = on, DF set)"
  echo "client qdisc: $(tc qdisc show dev "$LAB_IF" | head -1)"
  echo "offloads:"
  ethtool -k "$LAB_IF" 2>/dev/null \
    | grep -E '^(tcp-segmentation|generic-segmentation|generic-receive)-offload:' | sed 's/^/  /' || true
  echo "note: record the server's MTU, qdisc and PMTU setting too (sudo ./lab-conditions.sh show on Fedora)"
} > "$META"

echo "$HEADER" > "$CSV"

CAP_PID=""
cleanup() { [[ -n $CAP_PID ]] && kill -INT "$CAP_PID" 2>/dev/null; true; }
trap cleanup EXIT

# Capture the TLS port, ICMP (e.g. "fragmentation needed") and every IP fragment.
# Non-first fragments carry no TCP header, so "tcp port" alone would miss them.
# ICMP is captured from any source, because "fragmentation needed" comes from the
# router, not from the server.
CAP_FILTER="(host $SERVER_IP and (tcp port $SERVER_PORT or (ip[6:2] & 0x3fff != 0))) or icmp"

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

    if [[ $FLUSH -eq 1 ]]; then
      sudo -n ip route flush cache 2>/dev/null || die "sudo password expired; run 'sudo -v' and start again"
    fi
    sess_opts=()
    if [[ $RESUME -eq 1 ]]; then
      # Unmeasured full handshake that stores the session ticket. The short sleep
      # keeps the connection open long enough to receive the server's tickets.
      sess="$KEY_DIR/$base.sess"
      (sleep 0.5) | timeout 10 openssl s_client -connect "$SERVER_IP:$SERVER_PORT" -tls1_3 \
          "${gopts[@]}" "${vopts[@]}" -sess_out "$sess" >/dev/null 2>&1 || true
      sess_opts=(-sess_in "$sess")
    fi
    start_capture "$pcap"
    t0=$(date +%s.%N)
    if [[ $RESUME -eq 1 ]]; then
      # Without -brief, s_client prints "Reused, TLSv1.3, ..." for a resumed session.
      out=$(timeout 30 openssl s_client -connect "$SERVER_IP:$SERVER_PORT" -tls1_3 \
              "${gopts[@]}" "${vopts[@]}" "${sess_opts[@]}" -keylogfile "$keys" </dev/null 2>&1) || true
    else
      out=$(timeout 30 openssl s_client -connect "$SERVER_IP:$SERVER_PORT" -tls1_3 \
              "${gopts[@]}" "${vopts[@]}" -keylogfile "$keys" -brief </dev/null 2>&1) || true
    fi
    t1=$(date +%s.%N)
    stop_capture
    if [[ $FLUSH -eq 1 ]]; then
      # A handshake that timed out can leave a half-open connection whose unsent
      # data never gets through; reset it so the server is free for the next run.
      # Only connections to the TLS test port, never SSH or anything else.
      sudo -n ss -K dst "$SERVER_IP" dport = ":$SERVER_PORT" >/dev/null 2>&1 || true
    fi
    client_ms=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.3f", (b - a) * 1000 }')

    group=$(sed -nE 's/^Negotiated TLS1\.3 group: ([^ ]+).*/\1/p; s/^(Peer|Server) Temp Key: ([^,]+),.*/\2/p' \
              <<<"$out" | head -1)
    if [[ $RESUME -eq 1 ]]; then
      if grep -q '^Reused, ' <<<"$out" && [[ -z $group || ${group,,} == "${cexpect,,}" ]]; then
        ok=1
      else
        ok=0
        FAILED=$((FAILED + 1))
      fi
    elif grep -q 'CONNECTION ESTABLISHED' <<<"$out" && [[ ${group,,} == "${cexpect,,}" ]]; then
      ok=1
    else
      ok=0
      FAILED=$((FAILED + 1))
    fi
    metrics=$(analyse "$pcap" "$keys")
    echo "$LABEL,$cname,$run,${group:-NA},$ok,$MTU,$metrics,$client_ms,$base.pcapng" >> "$CSV"

    DONE=$((DONE + 1))
    printf '\r  %d/%d  (%s run %d)          ' "$DONE" "$TOTAL" "$cname" "$run"
    sleep 0.2
  done
done
echo
echo "finished:     $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$META"

echo
summarize "$CSV"
[[ $FAILED -eq 0 ]] || echo "WARNING: $FAILED handshake(s) failed or negotiated the wrong group (ok=0 in the CSV)"
[[ $RESUME -eq 0 || $FAILED -eq 0 ]] || echo "         With -P, ok=0 also means the session was not resumed: is s_server running without -num_tickets 0?"
echo "Files: $CSV, $META"
