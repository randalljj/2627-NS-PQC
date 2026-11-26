#!/usr/bin/env bash
# lab-conditions.sh - set or show network conditions on the lab interface.
# Same script on both VMs. Finds the lab interface by its 172.16.10.x address.
#
# Usage (with sudo):
#   sudo ./lab-conditions.sh show
#   sudo ./lab-conditions.sh reset
#   sudo ./lab-conditions.sh set [mtu N] [delay D] [jitter J] [loss L]
#   sudo ./lab-conditions.sh pmtud on|off
#
# Examples:
#   sudo ./lab-conditions.sh set mtu 1280             # smaller MTU: set it on BOTH VMs
#   sudo ./lab-conditions.sh set delay 25ms loss 1%    # applies to packets this VM sends
#   sudo ./lab-conditions.sh pmtud off                 # stop setting Don't Fragment (DF)
#
# Notes:
#   - delay and loss (tc netem) apply to traffic this VM SENDS. Delay set on one
#     VM adds that much to the round trip; set loss on both VMs to drop packets
#     in both directions.
#   - Each "set" replaces the previous netem settings; leave out delay/loss to
#     remove them. mtu is only changed when given.
#   - Changes are temporary: a reboot or re-activating the pq-lab profile goes
#     back to MTU 1500 and no netem. "reset" does the same immediately.
#   - pmtud off sets net.ipv4.ip_no_pmtu_disc=1, so TCP packets are sent without
#     DF. Only matters for the IP fragmentation tests.
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"

LAB_IF=$(ip -br -4 addr show | awk '{ sub(/@.*/, "", $1); for (i = 3; i <= NF; i++) if ($i ~ /^172\.16\.10\./) print $1 }' | head -1)
[[ -n $LAB_IF ]] || die "no interface with a 172.16.10.x address (is pq-lab up?)"

show() {
  echo "interface:  $LAB_IF ($(hostname))"
  echo "MTU:        $(cat "/sys/class/net/$LAB_IF/mtu")"
  echo "qdisc:      $(tc qdisc show dev "$LAB_IF" | head -1)"
  echo "PMTU disc:  net.ipv4.ip_no_pmtu_disc=$(sysctl -n net.ipv4.ip_no_pmtu_disc) (0 = on, DF set; 1 = off, no DF)"
}

case ${1:-show} in
  show)
    show
    ;;
  reset)
    tc qdisc del dev "$LAB_IF" root 2>/dev/null || true
    ip link set dev "$LAB_IF" mtu 1500
    sysctl -qw net.ipv4.ip_no_pmtu_disc=0
    show
    ;;
  set)
    shift
    mtu="" delay="" jitter="" loss=""
    while [[ $# -gt 0 ]]; do
      [[ $# -ge 2 ]] || die "missing value after '$1'"
      case $1 in
        mtu)    [[ $2 =~ ^[0-9]+$ && $2 -ge 576 && $2 -le 1500 ]] || die "mtu must be 576-1500"; mtu=$2 ;;
        delay)  [[ $2 =~ ^[0-9.]+(us|ms|s)$ ]] || die "delay like 25ms"; delay=$2 ;;
        jitter) [[ $2 =~ ^[0-9.]+(us|ms|s)$ ]] || die "jitter like 5ms"; jitter=$2 ;;
        loss)   [[ $2 =~ ^[0-9.]+%$ ]] || die "loss like 1%"; loss=$2 ;;
        *)      die "unknown setting '$1' (mtu, delay, jitter, loss)" ;;
      esac
      shift 2
    done
    [[ -z $jitter || -n $delay ]] || die "jitter needs a delay"
    [[ -n $mtu ]] && ip link set dev "$LAB_IF" mtu "$mtu"
    netem=()
    [[ -n $delay ]] && netem+=(delay "$delay")
    [[ -n $jitter ]] && netem+=("$jitter")
    [[ -n $loss ]] && netem+=(loss "$loss")
    if [[ ${#netem[@]} -gt 0 ]]; then
      tc qdisc replace dev "$LAB_IF" root netem "${netem[@]}" \
        || die "tc netem failed (on Fedora this needs kernel-modules-extra for the running kernel)"
    else
      tc qdisc del dev "$LAB_IF" root 2>/dev/null || true
    fi
    show
    ;;
  pmtud)
    case ${2:-} in
      on)  sysctl -qw net.ipv4.ip_no_pmtu_disc=0 ;;
      off) sysctl -qw net.ipv4.ip_no_pmtu_disc=1 ;;
      *)   die "use: pmtud on|off" ;;
    esac
    show
    ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
