#!/usr/bin/env bash
# certs-fedora.sh - certificate chains for the post-quantum certificate experiment.
#
# Run on Fedora as your normal user (no sudo).
#   ./certs-fedora.sh make            create all chains (once) and print their sizes
#   ./certs-fedora.sh serve <chain>   start s_server on port 4433 with that chain
#   ./certs-fedora.sh stop            stop that server
#   ./certs-fedora.sh status          show which chain is being served
#   ./certs-fedora.sh sizes           print the size table again
#
# Chains (each: root CA -> intermediate CA -> server certificate "pq-server"):
#   classical  the Assignment 1 Table IX chain: RSA-4096 root, ECDSA P-384
#              intermediate, ECDSA P-256 server certificate
#   mldsa65    ML-DSA-65 at every level (the main post-quantum case)
#   mldsa44    ML-DSA-44 at every level (smaller, NIST category 2)
#   mldsa87    ML-DSA-87 at every level (largest, NIST category 5)
#
# The server sends its certificate and the intermediate (-cert_chain), not the
# root, as a real server would. The client gets the root separately and checks
# the chain with measure-kali.sh -C.
#
# Files: ~/pq-lab/certs/<chain>/{root,int,leaf}.{key,crt}
#        ~/pq-lab/results/cert-sizes.txt          size table (for the report)
#        ~/pq-lab/results/cert-server-<chain>.log s_server output
# The existing ~/pq-lab/certs/server.{crt,key} used by every other experiment is
# not touched.
set -euo pipefail

BASE="$HOME/pq-lab/certs"
RES="$HOME/pq-lab/results"
PIDF="$BASE/cert-server.pid"
CHAINF="$BASE/cert-server.chain"
PORT=4433
CHAINS=(classical mldsa65 mldsa44 mldsa87)
DAYS=365
SAN="DNS:pq-server,IP:172.16.10.1,IP:10.99.2.2"

die() { echo "ERROR: $*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
valid_chain() { local c; for c in "${CHAINS[@]}"; do [[ $1 == "$c" ]] && return 0; done; return 1; }

# key algorithm per level: "root int leaf"
algs() {
  case $1 in
    classical) echo "RSA-4096 EC-P384 EC-P256" ;;
    mldsa65)   echo "ML-DSA-65 ML-DSA-65 ML-DSA-65" ;;
    mldsa44)   echo "ML-DSA-44 ML-DSA-44 ML-DSA-44" ;;
    mldsa87)   echo "ML-DSA-87 ML-DSA-87 ML-DSA-87" ;;
  esac
}

genkey() {  # alg out
  case $1 in
    RSA-4096) openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out "$2" ;;
    EC-P384)  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$2" ;;
    EC-P256)  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$2" ;;
    *)        openssl genpkey -algorithm "$1" -out "$2" ;;
  esac 2>/dev/null || die "cannot create a $1 key (does this OpenSSL support it?)"
  chmod 600 "$2"
}

# Digest option for a signature made with a key of this type. ML-DSA signs the
# message itself, so no digest is given.
digest() {
  case $1 in
    RSA-4096|EC-P384) echo "-sha384" ;;
    EC-P256)          echo "-sha256" ;;
    *)                echo "" ;;
  esac
}

make_chain() {  # chain
  local c=$1 d="$BASE/$1" ra ia la ext
  read -r ra ia la <<<"$(algs "$c")"
  mkdir -p "$d"
  ext="$d/ext.cnf"
  cat >"$ext" <<EOF
[int]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
[leaf]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = $SAN
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
  genkey "$ra" "$d/root.key"
  genkey "$ia" "$d/int.key"
  genkey "$la" "$d/leaf.key"
  # shellcheck disable=SC2046
  openssl req -x509 -new -key "$d/root.key" $(digest "$ra") -days "$DAYS" \
    -subj "/O=PQ Lab/CN=PQ Lab Root ($c)" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash" \
    -out "$d/root.crt" 2>/dev/null || die "$c: cannot create the root certificate"
  openssl req -new -key "$d/int.key" -subj "/O=PQ Lab/CN=PQ Lab Issuing CA ($c)" \
    -out "$d/int.csr" 2>/dev/null || die "$c: cannot create the intermediate request"
  # shellcheck disable=SC2046
  openssl x509 -req -in "$d/int.csr" -CA "$d/root.crt" -CAkey "$d/root.key" $(digest "$ra") \
    -set_serial "0x$(openssl rand -hex 16)" -days "$DAYS" -extfile "$ext" -extensions int \
    -out "$d/int.crt" 2>/dev/null || die "$c: cannot sign the intermediate"
  openssl req -new -key "$d/leaf.key" -subj "/CN=pq-server" \
    -out "$d/leaf.csr" 2>/dev/null || die "$c: cannot create the server certificate request"
  # shellcheck disable=SC2046
  openssl x509 -req -in "$d/leaf.csr" -CA "$d/int.crt" -CAkey "$d/int.key" $(digest "$ia") \
    -set_serial "0x$(openssl rand -hex 16)" -days "$DAYS" -extfile "$ext" -extensions leaf \
    -out "$d/leaf.crt" 2>/dev/null || die "$c: cannot sign the server certificate"
  rm -f "$d/int.csr" "$d/leaf.csr"
  openssl verify -CAfile "$d/root.crt" -untrusted "$d/int.crt" -verify_hostname pq-server \
    "$d/leaf.crt" >/dev/null || die "$c: the new chain does not verify"
}

der_len() { openssl x509 -in "$1" -outform DER | wc -c; }
spki_len() { openssl x509 -in "$1" -noout -pubkey | openssl pkey -pubin -outform DER | wc -c; }
sig_len() {  # bytes of the signature value (the certificate's last BIT STRING)
  openssl asn1parse -in "$1" | awk '/d=1/ && /BIT STRING/ { if (match($0, / l= *[0-9]+/)) { x = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", x); n = x } } END { print n - 1 }'
}

sizes() {
  local c d ra ia la f alg sent
  {
    echo "# Certificate chain sizes, $(date -u '+%Y-%m-%d %H:%M UTC'), $(openssl version)"
    echo "# DER = whole certificate; SPKI = public key field; sig = signature on the certificate."
    echo "# The server sends leaf + int (the root is not sent)."
    printf "%-10s %-5s %-10s %7s %7s %7s\n" chain cert key_alg DER SPKI sig
    for c in "${CHAINS[@]}"; do
      d="$BASE/$c"
      [[ -f $d/leaf.crt ]] || continue
      read -r ra ia la <<<"$(algs "$c")"
      sent=0
      for f in root int leaf; do
        case $f in root) alg=$ra ;; int) alg=$ia ;; leaf) alg=$la ;; esac
        printf "%-10s %-5s %-10s %7d %7d %7d\n" "$c" "$f" "$alg" \
          "$(der_len "$d/$f.crt")" "$(spki_len "$d/$f.crt")" "$(sig_len "$d/$f.crt")"
        [[ $f == root ]] || sent=$((sent + $(der_len "$d/$f.crt")))
      done
      printf "%-10s %-5s %-10s %7d   (leaf + int, as sent)\n" "$c" sent "" "$sent"
    done
  } | tee "$RES/cert-sizes.txt"
  echo "(saved to $RES/cert-sizes.txt)"
}

running() { [[ -f $PIDF ]] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }

cmd=${1:-}
case $cmd in
  make)
    [[ $EUID -ne 0 ]] || die "run as your normal user, not with sudo"
    mkdir -p "$BASE" "$RES"
    for c in "${CHAINS[@]}"; do
      if [[ -f $BASE/$c/leaf.crt ]]; then
        echo "$c: exists, kept (delete $BASE/$c to recreate it)"
      else
        echo "$c: creating ($(algs "$c"))"
        make_chain "$c"
      fi
    done
    echo
    sizes
    ;;
  sizes)
    sizes ;;
  serve)
    [[ $EUID -ne 0 ]] || die "run as your normal user, not with sudo"
    c=${2:-}
    valid_chain "$c" || die "usage: $0 serve <${CHAINS[*]// /|}>"
    [[ -f $BASE/$c/leaf.crt ]] || die "no $c chain yet; run '$0 make' first"
    if running; then
      echo "stopping the $(cat "$CHAINF" 2>/dev/null) server first"
      kill "$(cat "$PIDF")"; sleep 0.5
    fi
    rm -f "$PIDF" "$CHAINF"
    if ss -ltnH "sport = :$PORT" | grep -q .; then
      die "something else listens on port $PORT; stop the other s_server first (Ctrl+C in its window, or ./interop-servers-fedora.sh stop)"
    fi
    log="$RES/cert-server-$c.log"
    {
      echo "# $(date -u '+%Y-%m-%d %H:%M:%S UTC') $(openssl version)"
      echo "# openssl s_server -accept $PORT -tls1_3 -www -num_tickets 0 -cert $BASE/$c/leaf.crt -key $BASE/$c/leaf.key -cert_chain $BASE/$c/int.crt"
    } >"$log"
    setsid openssl s_server -accept "$PORT" -tls1_3 -www -num_tickets 0 \
      -cert "$BASE/$c/leaf.crt" -key "$BASE/$c/leaf.key" -cert_chain "$BASE/$c/int.crt" \
      >>"$log" 2>&1 </dev/null &
    echo $! >"$PIDF"; echo "$c" >"$CHAINF"
    sleep 1
    running || { tail -5 "$log" >&2; die "s_server did not start (log: $log)"; }
    echo "serving the $c chain on port $PORT (pid $(cat "$PIDF"), log $log)"
    ;;
  stop)
    if running; then kill "$(cat "$PIDF")"; echo "stopped the $(cat "$CHAINF") server"; else echo "no certificate server running"; fi
    rm -f "$PIDF" "$CHAINF"
    ;;
  status)
    if running; then echo "serving $(cat "$CHAINF") on port $PORT (pid $(cat "$PIDF"))"; else echo "no certificate server running"; fi
    ;;
  *)
    usage; exit 1 ;;
esac
