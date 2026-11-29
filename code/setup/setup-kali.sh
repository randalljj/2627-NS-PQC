#!/usr/bin/env bash
# setup-kali.sh - Kali client (pq-client) for the post-quantum TLS lab, Assignment 2.
#
# Run once after the OS install, at the VM console, from your normal account:
#     sudo ./setup-kali.sh
# Safe to re-run. If your adapter names differ from the defaults, override them:
#     sudo NAT_IF=eth0 LAB_IF=eth1 ./setup-kali.sh
#
# What it does:
#   1. Ties a DHCP profile to the NAT adapter and a static profile (pq-lab) to the
#      lab adapter, and deletes any other wired profiles that could grab an adapter.
#   2. Turns off TSO/GSO/GRO on the lab adapter (stored in the profile, so it
#      survives reboots) so captures show real on-the-wire segments.
#   3. Sets the hostname and adds the server to /etc/hosts.
#   4. Makes sure apt has a package source (adds the official kali-rolling mirror
#      if the installer left none, which happens when the NAT adapter was down
#      during the install), then installs capture tools, curl, Docker (for the
#      legacy OpenSSL 3.0 client in interop-kali.sh) and VirtualBox guest services
#      WITHOUT upgrading anything already installed, so OpenSSL stays at the
#      version recorded in the README. Lets your account capture without root
#      (wireshark group). Never run "apt upgrade" on the lab VMs.
#   5. Creates ~/pq-lab/{captures,certs,keys,results}; keys/ is private (700).
set -euo pipefail

HOSTNAME_NEW="pq-client"
NAT_IF="${NAT_IF:-eth0}"
LAB_IF="${LAB_IF:-eth1}"
LAB_ADDR="172.16.10.2/24"
PEER_IP="172.16.10.1"
PEER_NAME="pq-server"
NAT_PROFILE="nat-${NAT_IF}"
LAB_PROFILE="pq-lab"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo: sudo ./setup-kali.sh"
LAB_USER="${SUDO_USER:-}"
[[ -n $LAB_USER && $LAB_USER != root ]] || die "run with sudo from your normal account, not as root"
LAB_GROUP=$(id -gn "$LAB_USER")
LAB_HOME=$(getent passwd "$LAB_USER" | cut -d: -f6)

for ifc in "$NAT_IF" "$LAB_IF"; do
  ip link show "$ifc" >/dev/null 2>&1 \
    || die "interface $ifc not found (check 'ip -br link', then set NAT_IF/LAB_IF)"
done

# ---------------------------------------------------------------- network
profile_exists() { nmcli -g NAME connection show | grep -Fxq -- "$1"; }

ensure_profile() {  # name iface nmcli-settings...
  local name=$1 ifc=$2
  shift 2
  if profile_exists "$name"; then
    nmcli connection modify "$name" connection.interface-name "$ifc" "$@"
  else
    nmcli connection add type ethernet con-name "$name" ifname "$ifc" "$@" >/dev/null
  fi
}

activate() {  # name iface
  local name=$1 ifc=$2 active
  active=$(nmcli -g GENERAL.CONNECTION device show "$ifc" 2>/dev/null || true)
  if [[ $active == "$name" ]]; then
    nmcli device reapply "$ifc" >/dev/null 2>&1 || nmcli connection up "$name" >/dev/null
  else
    nmcli connection up "$name" >/dev/null
  fi
}

log "Network profiles: $NAT_PROFILE on $NAT_IF (DHCP), $LAB_PROFILE on $LAB_IF ($LAB_ADDR)"
ensure_profile "$NAT_PROFILE" "$NAT_IF" \
  connection.autoconnect yes ipv4.method auto ipv6.method auto
ensure_profile "$LAB_PROFILE" "$LAB_IF" \
  connection.autoconnect yes \
  ipv4.method manual ipv4.addresses "$LAB_ADDR" ipv4.gateway "" ipv4.dns "" \
  ipv4.never-default yes ipv6.method disabled \
  ethtool.feature-tso off ethtool.feature-gso off ethtool.feature-gro off

# Delete every other wired profile (e.g. "Wired connection 1"), since these are
# not tied to an adapter and can take the wrong one at boot.
while IFS= read -r line; do
  name=${line%:*}
  type=${line##*:}
  name=${name//\\:/:}
  if [[ $type == 802-3-ethernet && $name != "$NAT_PROFILE" && $name != "$LAB_PROFILE" ]]; then
    echo "    deleting stray profile: $name"
    nmcli connection delete "$name" >/dev/null
  fi
done < <(nmcli -g NAME,TYPE connection show)

activate "$NAT_PROFILE" "$NAT_IF"
activate "$LAB_PROFILE" "$LAB_IF"

log "Waiting for the NAT adapter to get a default route"
for _ in $(seq 1 30); do
  ip route show default dev "$NAT_IF" | grep -q . && break
  sleep 1
done
ip route show default dev "$NAT_IF" | grep -q . \
  || die "no default route on $NAT_IF; check the VirtualBox NAT adapter and re-run"

# ---------------------------------------------------------------- hostname
log "Hostname $HOSTNAME_NEW, /etc/hosts entry for $PEER_NAME"
if grep -q '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
  sed -i "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1\t$HOSTNAME_NEW/" /etc/hosts
else
  printf '127.0.1.1\t%s\n' "$HOSTNAME_NEW" >> /etc/hosts
fi
sed -i '/# pq-lab$/d' /etc/hosts
printf '%s\t%s\t# pq-lab\n' "$PEER_IP" "$PEER_NAME" >> /etc/hosts
hostnamectl set-hostname "$HOSTNAME_NEW"

# ---------------------------------------------------------------- packages
log "Checking apt package sources"
KALI_SOURCE="deb http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware"
has_source() {
  grep -hsE '^[[:space:]]*deb[[:space:]]' /etc/apt/sources.list /etc/apt/sources.list.d/*.list | grep -q . \
    || grep -hsE '^[[:space:]]*URIs:' /etc/apt/sources.list.d/*.sources | grep -q .
}
if has_source; then
  echo "    apt sources present"
else
  [[ -f /etc/apt/sources.list ]] && cp /etc/apt/sources.list "/etc/apt/sources.list.bak-$(date +%Y%m%d%H%M%S)"
  echo "$KALI_SOURCE" >> /etc/apt/sources.list
  echo "    no apt sources were configured; added: $KALI_SOURCE"
fi

log "Installing lab packages (no upgrades of installed packages)"
export DEBIAN_FRONTEND=noninteractive
echo "wireshark-common wireshark-common/install-setuid boolean true" | debconf-set-selections
apt-get update
apt-get install -y --no-upgrade tshark wireshark ethtool tcpdump iproute2 openssl git curl docker.io
systemctl enable --now docker >/dev/null 2>&1 || echo "    warning: could not start docker (interop-kali.sh -L skips the legacy client)"
dpkg-reconfigure -f noninteractive wireshark-common
usermod -aG wireshark "$LAB_USER"
# VirtualBox guest services (clipboard, display resize, time sync). Kali usually
# installs these already; this makes sure.
if [[ $(systemd-detect-virt 2>/dev/null) == oracle ]]; then
  apt-get install -y --no-upgrade virtualbox-guest-x11
fi

# Apply offload settings now as well (the profile re-applies them on every boot).
ethtool -K "$LAB_IF" tso off gso off gro off || true

# ---------------------------------------------------------------- lab dirs
log "Creating $LAB_HOME/pq-lab"
install -d -o "$LAB_USER" -g "$LAB_GROUP" -m 755 \
  "$LAB_HOME/pq-lab" "$LAB_HOME/pq-lab/captures" "$LAB_HOME/pq-lab/certs" "$LAB_HOME/pq-lab/results"
install -d -o "$LAB_USER" -g "$LAB_GROUP" -m 700 "$LAB_HOME/pq-lab/keys"

log "Done. Log out and back in (or reboot) so the wireshark group takes effect,"
echo "    then run ./verify-kali.sh as $LAB_USER (no sudo) and take the '02 after setup.sh' snapshot."
