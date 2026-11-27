#!/usr/bin/env bash
# setup-fedora.sh - Fedora Server (pq-server) for the post-quantum TLS lab, Assignment 2.
#
# Run once after the OS install, at the VM console (not over SSH, since it may
# briefly restart the lab adapter), from your normal account:
#     sudo ./setup-fedora.sh
# Safe to re-run. If your adapter names differ from the defaults, override them:
#     sudo NAT_IF=enp0s3 LAB_IF=enp0s8 ./setup-fedora.sh
#
# What it does:
#   1. Ties a DHCP profile to the NAT adapter and a static profile (pq-lab) to the
#      lab adapter, and deletes any other wired profiles that could grab an adapter.
#   2. Turns off TSO/GSO/GRO on the lab adapter (stored in the profile, so it
#      survives reboots) so captures show real on-the-wire segments.
#   3. Puts the lab adapter in the firewalld "internal" zone and opens 4433/tcp
#      there only. The NAT side stays closed.
#   4. Sets the hostname and adds the client to /etc/hosts.
#   5. Installs capture tools, tc/netem (kernel-modules-extra, for delay and
#      loss tests) and VirtualBox guest services, without upgrading what is
#      already installed.
#   6. Creates ~/pq-lab/{captures,certs,keys,results}; keys/ is private (700).
# The system crypto policy is left at its current value; verify-fedora.sh records it.
set -euo pipefail

HOSTNAME_NEW="pq-server"
NAT_IF="${NAT_IF:-enp0s3}"
LAB_IF="${LAB_IF:-enp0s8}"
LAB_ADDR="172.16.10.1/24"
PEER_IP="172.16.10.2"
PEER_NAME="pq-client"
NAT_PROFILE="nat-${NAT_IF}"
LAB_PROFILE="pq-lab"
LAB_ZONE="internal"
TLS_PORT="4433"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo: sudo ./setup-fedora.sh"
LAB_USER="${SUDO_USER:-}"
[[ -n $LAB_USER && $LAB_USER != root ]] || die "run with sudo from your normal account, not as root"
LAB_GROUP=$(id -gn "$LAB_USER")
LAB_HOME=$(getent passwd "$LAB_USER" | cut -d: -f6)

for ifc in "$NAT_IF" "$LAB_IF"; do
  ip link show "$ifc" >/dev/null 2>&1 \
    || die "interface $ifc not found (check 'ip -br link', then set NAT_IF/LAB_IF)"
done
[[ -n ${SSH_CONNECTION:-} ]] \
  && echo "NOTE: running over SSH. If the session drops, log in at the console and re-run."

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
  connection.autoconnect yes connection.zone "$LAB_ZONE" \
  ipv4.method manual ipv4.addresses "$LAB_ADDR" ipv4.gateway "" ipv4.dns "" \
  ipv4.never-default yes ipv6.method disabled \
  ethtool.feature-tso off ethtool.feature-gso off ethtool.feature-gro off

# Delete every other wired profile (e.g. "Wired connection 2"), since these are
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

# ---------------------------------------------------------------- firewall
log "Firewall: $LAB_IF in zone '$LAB_ZONE', port $TLS_PORT/tcp open there only"
if systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --zone="$LAB_ZONE" --add-port="$TLS_PORT/tcp" >/dev/null
  firewall-cmd --reload >/dev/null
  firewall-cmd --zone="$LAB_ZONE" --change-interface="$LAB_IF" >/dev/null || true
else
  echo "    firewalld is not running; skipping (nothing is blocked)"
fi

# ---------------------------------------------------------------- hostname
log "Hostname $HOSTNAME_NEW, /etc/hosts entry for $PEER_NAME"
sed -i '/# pq-lab$/d' /etc/hosts
printf '%s\t%s\t# pq-lab\n' "$PEER_IP" "$PEER_NAME" >> /etc/hosts
hostnamectl set-hostname "$HOSTNAME_NEW"

# ---------------------------------------------------------------- packages
log "Installing lab packages (no upgrades of installed packages)"
dnf install -y openssl wireshark-cli ethtool tcpdump iproute-tc git
# netem (tc delay/loss) is in kernel-modules-extra; it must match the running kernel.
if ! dnf install -y "kernel-modules-extra-$(uname -r)"; then
  echo "WARNING: kernel-modules-extra-$(uname -r) not available."
  echo "         Run 'sudo dnf upgrade --refresh', reboot, and re-run setup-fedora.sh if you need netem."
fi
usermod -aG wireshark "$LAB_USER"
# VirtualBox guest services (time sync with the host). The drivers are in the kernel.
if [[ $(systemd-detect-virt 2>/dev/null) == oracle ]]; then
  dnf install -y virtualbox-guest-additions
  systemctl enable --now vboxservice
fi

# Apply offload settings now as well (the profile re-applies them on every boot).
ethtool -K "$LAB_IF" tso off gso off gro off || true

# ---------------------------------------------------------------- lab dirs
log "Creating $LAB_HOME/pq-lab"
install -d -o "$LAB_USER" -g "$LAB_GROUP" -m 755 \
  "$LAB_HOME/pq-lab" "$LAB_HOME/pq-lab/captures" "$LAB_HOME/pq-lab/certs" "$LAB_HOME/pq-lab/results"
install -d -o "$LAB_USER" -g "$LAB_GROUP" -m 700 "$LAB_HOME/pq-lab/keys"

log "Done. Log out and back in (or reboot) so the wireshark group takes effect,"
echo "    then run ./verify-fedora.sh as $LAB_USER (no sudo) and take the '02 after setup.sh' snapshot."
