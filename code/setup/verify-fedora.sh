#!/usr/bin/env bash
# verify-fedora.sh - check and record the lab environment, Assignment 2.
#
# Run as your normal user (no sudo) after setup-fedora.sh, and again before each round
# of measurements:
#     ./verify-fedora.sh
# Writes ~/pq-lab/results/verify-<host>-<timestamp>.txt (the report) and
# packages-<host>-<timestamp>.txt (full package list). Each group member runs it
# on their own VMs; compare reports with: diff <theirs> <yours>
#
# verify-kali.sh and verify-fedora.sh are identical apart from the settings block below.

# ---- settings for this VM -------------------------------------------------
ROLE="server"
LAB_IP="172.16.10.1"
PEER_IP="172.16.10.2"
DNS_TEST="fedoraproject.org"
# ---------------------------------------------------------------------------

set -uo pipefail
export LC_ALL=C

OUT_DIR="$HOME/pq-lab/results"
mkdir -p "$OUT_DIR"
STAMP=$(date +%Y%m%d-%H%M%S)
HOST=$(hostname)
REPORT="$OUT_DIR/verify-$HOST-$STAMP.txt"
PKGLIST="$OUT_DIR/packages-$HOST-$STAMP.txt"
PASSES=0
FAILS=0

section() { printf '\n## %s\n' "$*"; }
pass() { echo "PASS  $*"; PASSES=$((PASSES + 1)); }
fail() { echo "FAIL  $*"; FAILS=$((FAILS + 1)); }
check() {  # description command...
  local desc=$1
  shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

if command -v dpkg-query >/dev/null; then OS_FAMILY=debian; else OS_FAMILY=fedora; fi

# Find the lab interface by its IP, since the NAT adapter also exists.
LAB_IF=$(ip -br -4 addr show | awk -v ip="$LAB_IP" \
  '{ sub(/@.*/, "", $1); for (i = 3; i <= NF; i++) if ($i ~ "^" ip "/") print $1 }')

# One TLS 1.3 handshake over loopback, forced to a single group, so success
# means this OpenSSL build and its policy accept that group and certificate type.
tls_loopback() {  # label cert-type group port
  local label=$1 certtype=$2 group=$3 port=$4 dir out spid
  dir=$(mktemp -d)
  case $certtype in
    ecdsa-p256) openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
                  -out "$dir/key.pem" >/dev/null 2>&1 ;;
    ml-dsa-65)  openssl genpkey -algorithm ML-DSA-65 -out "$dir/key.pem" >/dev/null 2>&1 ;;
  esac
  if [[ ! -s $dir/key.pem ]] || ! openssl req -x509 -key "$dir/key.pem" -subj "/CN=loopback" \
       -days 1 -out "$dir/cert.pem" >/dev/null 2>&1; then
    fail "$label (cannot create $certtype certificate)"
    rm -rf "$dir"
    return
  fi
  openssl s_server -accept "127.0.0.1:$port" -cert "$dir/cert.pem" -key "$dir/key.pem" \
    -tls1_3 -groups "$group" -www -naccept 1 >/dev/null 2>&1 </dev/null &
  spid=$!
  sleep 1
  out=$(timeout 10 openssl s_client -connect "127.0.0.1:$port" -tls1_3 -groups "$group" \
          -brief </dev/null 2>&1)
  kill "$spid" 2>/dev/null
  wait "$spid" 2>/dev/null
  rm -rf "$dir"
  if grep -q 'TLSv1.3' <<<"$out"; then
    pass "$label"
  else
    fail "$label"
  fi
  grep -iE 'protocol version|ciphersuite|group|temp key|signature type' <<<"$out" | sed 's/^/      /'
}

{
  echo "# verify-fedora.sh report: $HOST ($ROLE), $(date -u '+%Y-%m-%d %H:%M UTC')"

  section "System"
  echo "hostname: $HOST"
  grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release
  echo "kernel:   $(uname -r)"
  echo "vCPUs:    $(nproc), RAM: $(awk '/MemTotal/ {printf "%.1f GB", $2 / 1048576}' /proc/meminfo)"
  echo "virt:     $(systemd-detect-virt 2>/dev/null || echo unknown), clocksource: $(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)"

  section "OpenSSL"
  openssl version -a
  if command -v update-crypto-policies >/dev/null; then
    echo "crypto policy: $(update-crypto-policies --show)"
  fi

  section "Key packages"
  if [[ $OS_FAMILY == debian ]]; then
    dpkg-query -W -f='${Package} ${Version}\n' 'openssl' 'libssl3*' 'tshark' \
      'wireshark-common' 'ethtool' 'iproute2' 'curl' 'docker.io' 2>/dev/null
  else
    rpm -q openssl openssl-libs crypto-policies wireshark-cli ethtool iproute-tc \
      "kernel-modules-extra-$(uname -r)"
  fi

  section "Network"
  ip -br -4 addr show
  echo
  nmcli -f NAME,DEVICE,TYPE,AUTOCONNECT connection show
  echo
  ip -4 route show
  if [[ -n $LAB_IF ]]; then
    pass "lab interface found: $LAB_IF has $LAB_IP"
    echo "      MTU: $(cat "/sys/class/net/$LAB_IF/mtu")"
  else
    fail "no interface has $LAB_IP (is pq-lab up?)"
  fi
  while IFS= read -r line; do
    name=${line%:*}
    bound=${line##*:}
    [[ -z $name ]] && continue
    if [[ -n $bound ]]; then
      pass "profile '$name' tied to $bound"
    else
      fail "profile '$name' is not tied to an interface"
    fi
  done < <(for c in $(nmcli -g UUID,TYPE connection show | awk -F: '$2 == "802-3-ethernet" {print $1}'); do
             echo "$(nmcli -g connection.id connection show "$c"):$(nmcli -g connection.interface-name connection show "$c")"
           done)

  section "Lab adapter offloads (should all be off)"
  if [[ -n $LAB_IF ]]; then
    for f in tcp-segmentation-offload generic-segmentation-offload generic-receive-offload; do
      state=$(ethtool -k "$LAB_IF" 2>/dev/null | awk -F': ' -v f="$f" '$1 == f {print $2}')
      if [[ $state == off* ]]; then pass "$f: $state"; else fail "$f: ${state:-unknown}"; fi
    done
  fi

  if [[ $ROLE == server ]]; then
    section "Firewall"
    zone=$(nmcli -g connection.zone connection show pq-lab 2>/dev/null)
    echo "pq-lab zone: ${zone:-default}"
    ports=$(firewall-cmd --zone="${zone:-internal}" --list-ports 2>/dev/null)
    if [[ -z $ports ]]; then
      echo "      (could not read firewalld as a normal user; run: sudo firewall-cmd --zone=internal --list-ports)"
    elif grep -qw '4433/tcp' <<<"$ports"; then
      pass "4433/tcp open in zone ${zone:-internal}"
    else
      fail "4433/tcp not open in zone ${zone:-internal} (open ports: $ports)"
    fi
  fi

  if [[ $ROLE == client ]]; then
    section "Packages and interoperability tools"
    check "apt has a package source (setup-kali.sh adds kali-rolling if none)" bash -c \
      "grep -hsE '^[[:space:]]*deb[[:space:]]' /etc/apt/sources.list /etc/apt/sources.list.d/*.list | grep -q . || grep -hsE '^[[:space:]]*URIs:' /etc/apt/sources.list.d/*.sources | grep -q ."
    check "curl installed" command -v curl
    check "docker installed" command -v docker
    check "docker service running" systemctl is-active --quiet docker
    echo "      legacy client image pqlab-legacy-ossl30: built by interop-kali.sh on first use"
  fi

  section "Capture permissions"
  check "user $(id -un) is in the wireshark group (log out and in after setup-fedora.sh)" \
    bash -c 'id -nG | grep -qw wireshark'
  if [[ -n $LAB_IF ]]; then
    check "dumpcap can open $LAB_IF without root" bash -c "dumpcap -D 2>/dev/null | grep -qw '$LAB_IF'"
  fi

  section "Connectivity"
  check "ping peer $PEER_IP over the lab network" ping -c 2 -W 2 "$PEER_IP"
  check "DNS and internet through NAT ($DNS_TEST)" getent hosts "$DNS_TEST"

  section "Post-quantum algorithm support"
  echo "KEMs:"
  openssl list -kem-algorithms 2>/dev/null | grep -iE 'ml-?kem' | sed 's/^/  /'
  echo "Signatures (ML-DSA / SLH-DSA):"
  openssl list -signature-algorithms 2>/dev/null | grep -iE 'ml-?dsa|slh-?dsa' | sed 's/^/  /'
  echo "TLS groups:"
  openssl list -tls-groups 2>/dev/null | sed 's/^/  /' || echo "  (this OpenSSL has no 'list -tls-groups')"
  check "ML-KEM available" bash -c "openssl list -kem-algorithms | grep -qi 'ml-kem'"
  check "ML-DSA available" bash -c "openssl list -signature-algorithms | grep -qi 'ml-dsa'"

  section "Loopback TLS 1.3 handshakes"
  tls_loopback "classical: x25519 + ECDSA P-256 cert" ecdsa-p256 x25519 44331
  tls_loopback "hybrid: X25519MLKEM768 + ECDSA P-256 cert" ecdsa-p256 X25519MLKEM768 44332
  tls_loopback "post-quantum cert: X25519MLKEM768 + ML-DSA-65 cert" ml-dsa-65 X25519MLKEM768 44333

  section "Summary"
  echo "$PASSES passed, $FAILS failed"
} 2>&1 | tee "$REPORT"

if [[ $OS_FAMILY == debian ]]; then
  dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\n' | sort > "$PKGLIST"
else
  rpm -qa --qf '%{NAME}\t%{VERSION}-%{RELEASE}\t%{ARCH}\n' | sort > "$PKGLIST"
fi

echo
echo "Report:       $REPORT"
echo "Package list: $PKGLIST"
