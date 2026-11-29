#!/usr/bin/env bash
# cpu-bench.sh - CPU cost of the classical and post-quantum algorithms (openssl speed).
#
# Run on BOTH VMs as your normal user, with no other test running:
#   ./cpu-bench.sh            3 seconds per algorithm (about 2 minutes)
#   ./cpu-bench.sh -s 10      10 seconds per algorithm (steadier numbers)
#
# Algorithms (each run separately, so one unsupported name does not stop the rest):
#   key exchange: X25519 (ecdhx25519), ML-KEM-512/768/1024
#   signatures:   ECDSA P-256, ECDSA P-384, RSA-4096, ML-DSA-44/65/87
# openssl speed reports operations per second; for a KEM: keygen, encaps, decaps;
# for a signature: sign and verify (ML-DSA also keygen).
#
# Output: ~/pq-lab/results/cpu-<host>-<time>.txt (versions, CPU, raw openssl output).
set -euo pipefail

SECS=3
while getopts "s:h" opt; do
  case $opt in
    s) SECS=$OPTARG ;;
    *) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
  esac
done
[[ $SECS =~ ^[0-9]+$ && $SECS -ge 1 ]] || { echo "seconds must be a positive number" >&2; exit 1; }

ALGS=(ecdhx25519 ML-KEM-512 ML-KEM-768 ML-KEM-1024
      ecdsap256 ecdsap384 rsa4096 ML-DSA-44 ML-DSA-65 ML-DSA-87)

RES="$HOME/pq-lab/results"
mkdir -p "$RES"
OUT="$RES/cpu-$(hostname)-$(date +%Y%m%d-%H%M%S).txt"

{
  echo "# cpu-bench.sh, $(hostname), $(date -u '+%Y-%m-%d %H:%M UTC')"
  echo "# openssl:  $(openssl version)"
  echo "# kernel:   $(uname -r)"
  echo "# cpu:      $(awk -F': ' '/model name/ { print $2; exit }' /proc/cpuinfo), $(nproc) vCPU"
  echo "# load:     $(cut -d' ' -f1-3 /proc/loadavg) (1, 5, 15 min)"
  openssl version -b -o -c 2>/dev/null | sed 's/^/# /' || true
  echo "# seconds per algorithm: $SECS (single thread)"
} | tee "$OUT"

for a in "${ALGS[@]}"; do
  echo | tee -a "$OUT"
  echo "=== $a ===" | tee -a "$OUT"
  if ! openssl speed -seconds "$SECS" "$a" 2>&1 \
       | grep -v -e '^Doing ' -e '^[+]' -e '^version:' -e '^built on:' -e '^options:' \
              -e '^compiler:' -e '^CPUINFO:' | tee -a "$OUT"; then
    echo "(not supported by this OpenSSL)" | tee -a "$OUT"
  fi
done

echo
echo "Saved to $OUT"
