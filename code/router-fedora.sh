#!/usr/bin/env bash
# router-fedora.sh - a router with a small-MTU link inside the Fedora VM, for the
# IP fragmentation tests. Run on Fedora with sudo. Nothing here survives a reboot.
#
# Layout (two network namespaces inside Fedora):
#
#   Kali 172.16.10.2 ---- pqcIntNet, MTU 1500 ---- enp0s8 172.16.10.1   Fedora = router 1
#                                                  pqr0   10.99.1.1
#                                                    |  bottleneck link, MTU N (default 1280)
#                                                  pqr1   10.99.1.2     namespace pqmid = router 2
#                                                  pqm0   10.99.2.1
#                                                    |  MTU 1500
#                                                  pqs0   10.99.2.2     namespace pqsrv = test server
#
# Both endpoints keep MTU 1500, so TCP still uses a 1460-byte MSS and sends
# 1500-byte packets. Only the routers meet the small link:
#   - client-to-server packets are too big at Fedora (router 1),
#   - server-to-client packets are too big at pqmid (router 2).
# With Don't Fragment (DF) set, a router drops the packet and returns ICMP
# "fragmentation needed"; the sender lowers its packet size (PMTU discovery).
# With DF clear, the router splits the packet into IP fragments.
#
# Usage: sudo ./router-fedora.sh <command>
#   up [mtu N]        build it (default MTU 1280 on the bottleneck link)
#   down              remove everything and restore IP forwarding
#   mtu N             change the bottleneck MTU (576-1500)
#   df on|off         DF on the SERVER's packets (on = PMTU discovery, the default);
#                     restart the server afterwards, the old one keeps the old setting
#   icmp block|allow  drop the routers' "fragmentation needed" messages (PMTU black hole)
#   flush on|off      clear the server's learned path MTU every 0.2 s, so every
#                     handshake starts without it (off = the server remembers it)
#   server            run the TLS test server in pqsrv (foreground; Ctrl+C to stop)
#   show              current settings
#
# On Kali: route the test network through Fedora, then point measure-kali.sh at
# the server in pqsrv. DF on the CLIENT's packets is set with lab-conditions.sh.
#   sudo ip route add 10.99.2.0/24 via 172.16.10.1 dev eth1
#   ./measure-kali.sh -s 10.99.2.2 -F -l frag-mtu1280-df
set -euo pipefail

NS_MID=pqmid
NS_SRV=pqsrv
SRV_IP=10.99.2.2
CLIENT_IP=172.16.10.2
LAB_IP=172.16.10.1
STATE=/run/pq-router
FLUSH_PID=$STATE/flush.pid
ZONE=internal

die() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"

is_up() { [[ -e /run/netns/$NS_MID && -e /run/netns/$NS_SRV ]]; }
need_up() { is_up || die "the router is not up; run: sudo ./router-fedora.sh up"; }
in_mid() { ip netns exec "$NS_MID" "$@"; }
in_srv() { ip netns exec "$NS_SRV" "$@"; }

check_mtu() { [[ $1 =~ ^[0-9]+$ && $1 -ge 576 && $1 -le 1500 ]] || die "mtu must be 576-1500"; }

offloads_off() {  # namespace-or-empty device
  if [[ -n $1 ]]; then
    ip netns exec "$1" ethtool -K "$2" tso off gso off gro off >/dev/null 2>&1 || true
  else
    ethtool -K "$2" tso off gso off gro off >/dev/null 2>&1 || true
  fi
}

flush_stop() {
  if [[ -f $FLUSH_PID ]]; then
    kill "$(cat "$FLUSH_PID")" 2>/dev/null || true
    rm -f "$FLUSH_PID"
  fi
}

icmp_allow() {
  nft delete table inet pqrouter 2>/dev/null || true
  in_mid nft delete table inet pqrouter 2>/dev/null || true
}

show() {
  if ! is_up; then echo "router: down"; return; fi
  local df flush icmp cached
  df=$(in_srv sysctl -n net.ipv4.ip_no_pmtu_disc)
  flush="off"; [[ -f $FLUSH_PID ]] && kill -0 "$(cat "$FLUSH_PID")" 2>/dev/null && flush="on"
  icmp="allowed"; nft list table inet pqrouter >/dev/null 2>&1 && icmp="BLOCKED"
  cached=$(in_srv ip route get "$CLIENT_IP" 2>/dev/null | grep -o 'mtu [0-9]*' || true)
  echo "router:            up"
  echo "bottleneck MTU:    $(cat /sys/class/net/pqr0/mtu) (pqr0 <-> pqmid/pqr1)"
  echo "server:            $SRV_IP in namespace $NS_SRV, MTU $(in_srv cat /sys/class/net/pqs0/mtu)"
  echo "server DF:         $([[ $df == 0 ]] && echo "on (PMTU discovery)" || echo "off (routers fragment)")"
  echo "server PMTU flush: $flush"
  echo "server's cached path MTU to Kali: ${cached:-none}"
  echo "ICMP frag-needed:  $icmp"
  if [[ $icmp == BLOCKED ]]; then
    echo "  dropped so far:  Fedora $(nft list table inet pqrouter 2>/dev/null | grep -o 'packets [0-9]*' | head -1), pqmid $(in_mid nft list table inet pqrouter 2>/dev/null | grep -o 'packets [0-9]*' | head -1)"
  fi
  echo "IP forwarding:     Fedora $(sysctl -n net.ipv4.ip_forward), pqmid $(in_mid sysctl -n net.ipv4.ip_forward)"
}

cmd=${1:-show}
shift || true

case $cmd in
  up)
    is_up && die "already up; run 'down' first"
    mtu=1280
    if [[ ${1:-} == mtu ]]; then mtu=${2:-}; fi
    check_mtu "$mtu"
    ip addr show | grep -q "inet $LAB_IP/" || die "this VM does not have $LAB_IP (run this on Fedora)"
    mkdir -p "$STATE"
    sysctl -n net.ipv4.ip_forward > "$STATE/ip_forward.orig"

    ip netns add "$NS_MID"
    ip netns add "$NS_SRV"
    ip link add pqr0 mtu "$mtu" type veth peer name pqr1 mtu "$mtu" netns "$NS_MID"
    ip -n "$NS_MID" link add pqm0 type veth peer name pqs0 netns "$NS_SRV"

    ip addr add 10.99.1.1/24 dev pqr0
    ip link set pqr0 up
    ip -n "$NS_MID" addr add 10.99.1.2/24 dev pqr1
    ip -n "$NS_MID" addr add 10.99.2.1/24 dev pqm0
    ip -n "$NS_MID" link set lo up
    ip -n "$NS_MID" link set pqr1 up
    ip -n "$NS_MID" link set pqm0 up
    ip -n "$NS_SRV" addr add "$SRV_IP/24" dev pqs0
    ip -n "$NS_SRV" link set lo up
    ip -n "$NS_SRV" link set pqs0 up

    ip route add 10.99.2.0/24 via 10.99.1.2 dev pqr0
    ip -n "$NS_MID" route add default via 10.99.1.1
    ip -n "$NS_SRV" route add default via 10.99.2.1

    sysctl -qw net.ipv4.ip_forward=1
    in_mid sysctl -qw net.ipv4.ip_forward=1
    in_srv sysctl -qw net.ipv4.ip_no_pmtu_disc=0

    # No segmentation or receive offloads anywhere on the path, so every packet
    # on the wire is a real packet (same reason as on the lab interfaces).
    offloads_off "" pqr0
    offloads_off "$NS_MID" pqr1
    offloads_off "$NS_MID" pqm0
    offloads_off "$NS_SRV" pqs0

    # firewalld: put pqr0 in the same zone as the lab interface and allow
    # forwarding inside that zone. Runtime only, so a reload or reboot undoes it.
    if systemctl is-active --quiet firewalld 2>/dev/null; then
      firewall-cmd -q --zone="$ZONE" --add-interface=pqr0
      if ! firewall-cmd -q --zone="$ZONE" --query-forward; then
        firewall-cmd -q --zone="$ZONE" --add-forward
        touch "$STATE/firewalld_forward_added"
      fi
    fi

    show
    echo
    echo "Next, on Kali:  sudo ip route add 10.99.2.0/24 via $LAB_IP dev eth1"
    echo "On Fedora:      sudo ./router-fedora.sh server     (leave it running)"
    ;;

  down)
    flush_stop
    if is_up; then icmp_allow; fi
    nft delete table inet pqrouter 2>/dev/null || true
    if systemctl is-active --quiet firewalld 2>/dev/null; then
      firewall-cmd -q --zone="$ZONE" --remove-interface=pqr0 2>/dev/null || true
      if [[ -f $STATE/firewalld_forward_added ]]; then
        firewall-cmd -q --zone="$ZONE" --remove-forward || true
      fi
    fi
    ip netns del "$NS_SRV" 2>/dev/null || true
    ip netns del "$NS_MID" 2>/dev/null || true   # removes pqr1, and with it pqr0
    if [[ -f $STATE/ip_forward.orig ]]; then
      sysctl -qw net.ipv4.ip_forward="$(cat "$STATE/ip_forward.orig")"
    fi
    rm -rf "$STATE"
    echo "router: down (IP forwarding is $(sysctl -n net.ipv4.ip_forward))"
    echo "On Kali:  sudo ip route del 10.99.2.0/24"
    ;;

  mtu)
    need_up
    check_mtu "${1:-}"
    ip link set pqr0 mtu "$1"
    in_mid ip link set pqr1 mtu "$1"
    show
    ;;

  df)
    need_up
    case ${1:-} in
      on)  in_srv sysctl -qw net.ipv4.ip_no_pmtu_disc=0 ;;
      off) in_srv sysctl -qw net.ipv4.ip_no_pmtu_disc=1 ;;
      *)   die "use: df on|off" ;;
    esac
    in_srv ip route flush cache
    show
    echo
    echo "NOTE: restart the server now (Ctrl+C, then 'sudo ./router-fedora.sh server')."
    echo "      Connections inherit DF from the listening socket, so a server started"
    echo "      before this change keeps the old setting."
    ;;

  icmp)
    need_up
    case ${1:-} in
      block)
        icmp_allow
        for ns in "" "$NS_MID"; do
          run=(); [[ -n $ns ]] && run=(ip netns exec "$ns")
          "${run[@]}" nft add table inet pqrouter
          "${run[@]}" nft add chain inet pqrouter out '{ type filter hook output priority 0; }'
          "${run[@]}" nft add rule inet pqrouter out icmp type destination-unreachable icmp code frag-needed counter drop
        done
        ;;
      allow) icmp_allow ;;
      *)     die "use: icmp block|allow" ;;
    esac
    show
    ;;

  flush)
    need_up
    case ${1:-} in
      on)
        flush_stop
        setsid bash -c "while :; do ip netns exec $NS_SRV ip route flush cache 2>/dev/null; sleep 0.2; done" \
          >/dev/null 2>&1 </dev/null &
        echo $! > "$FLUSH_PID"
        ;;
      off) flush_stop ;;
      *)   die "use: flush on|off" ;;
    esac
    show
    ;;

  server)
    need_up
    user=${SUDO_USER:-}
    [[ -n $user && $user != root ]] || die "run with sudo from your normal account"
    home=$(getent passwd "$user" | cut -d: -f6)
    cert=$home/pq-lab/certs/server.crt
    key=$home/pq-lab/certs/server.key
    [[ -f $cert && -f $key ]] || die "no certificate at $cert (create it as in README section 7)"
    echo "TLS server on $SRV_IP:4433 in namespace $NS_SRV (Ctrl+C to stop)"
    exec ip netns exec "$NS_SRV" runuser -u "$user" -- \
      openssl s_server -accept 4433 -tls1_3 -www -num_tickets 0 -cert "$cert" -key "$key"
    ;;

  show)
    show
    ;;

  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
