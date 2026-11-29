# Measurement results

Results of `measure-kali.sh`. Each series has:

- `measure-<label>-<time>.csv`: one row per handshake, as recorded
- `measure-<label>-<time>.reanalysed.csv`: the same handshakes re-analysed from
  the saved captures with the final analysis code (`measure-kali.sh -R`).
  **Use these.**
- `measure-<label>-<time>.meta.txt`: versions and Kali-side conditions

Summary tables made with `summarize.py` are in `../summary/`.

## Common setup (all series)

| Item | Value |
|---|---|
| Client | Kali `pq-client`, 172.16.10.2, OpenSSL 3.6.3, `openssl s_client -tls1_3` |
| Server | Fedora `pq-server`, 172.16.10.1:4433, OpenSSL 4.0.3, crypto policy DEFAULT |
| Server command | `openssl s_server -accept 4433 -tls1_3 -www -num_tickets 0 -cert server.crt -key server.key` |
| Server certificate | self-signed ECDSA P-256, CN=pq-server |
| Link | VirtualBox Internal Network `pqcIntNet`; TSO/GSO/GRO off on both lab interfaces |
| Client configurations | `classical` (`-groups x25519`), `hybrid-only` (`-groups X25519MLKEM768`), `hybrid-default` (no `-groups`; OpenSSL default list, X25519MLKEM768 negotiated) |
| Order | the three configurations in random order within each round |
| Dates | 2026-11-26 (direct link), 2026-11-27 (through the router), 2026-11-29 (resumption) |

Network conditions were set with `lab-conditions.sh`. netem applies to packets
the VM *sends*, so delay or loss on Fedora affects server-to-client packets and
on Kali client-to-server packets.

## Current series

| Label | Time stamp | Runs/config | MTU (both VMs) | Kali netem | Fedora netem | Script |
|---|---|---|---|---|---|---|
| baseline | 20261126-153027 | 30 | 1500 | none | none | v1, re-analysed |
| mtu1280 | 20261126-161253 | 30 | 1280 | none | none | v1, re-analysed |
| mtu1000 | 20261126-162159 | 30 | 1000 | none | none | v1, re-analysed |
| mtu576 | 20261126-162657 | 30 | 576 | none | none | v1, re-analysed |
| delay25 | 20261126-184847 | 30 | 1500 | none | delay 25ms | v2, re-analysed |
| delay25-sloss5 | 20261126-185212 | 100 | 1500 | none | delay 25ms, loss 5% | v2, re-analysed |
| delay25-closs5 | 20261126-190603 | 100 | 1500 | loss 5% | delay 25ms | v2, re-analysed |

### IP fragmentation series (2026-11-27, through the router in Fedora)

Server `10.99.2.2` in namespace `pqsrv`, reached through Fedora (router 1) and
namespace `pqmid` (router 2) over a bottleneck link with MTU 1280 (see
`router-fedora.sh`). Both endpoints MTU 1500. Delay 25ms on Fedora `enp0s8`.
Kali route: `10.99.2.0/24 via 172.16.10.1`. Script v4 (v5 for the black-hole runs).
`-F` = Kali forgets its learned path MTU before every handshake; "server flush on"
= the server's learned path MTU is cleared every 0.2 s.

| Label | Time stamp | Runs/config | DF (Kali / server) | ICMP frag-needed | Learned MTU | MTU probing | Result |
|---|---|---|---|---|---|---|---|
| frag1280-df | 20261127-182824 | 30 | on / on | allowed | forgotten (-F, flush on) | off | hybrid +1 RTT (path MTU discovery) |
| frag1280-df-cached | 20261127-184319 | 30 | on / on | allowed | remembered (no -F, flush off) | off | only the first hybrid handshake pays |
| frag1280-nodf | 20261127-185421 | 30 | off / off | allowed | forgotten | off | routers fragment, no extra delay |
| frag1280-blackhole | 20261127-192759 | 5 | on / on | blocked | forgotten | off | hybrid fails (30 s timeout), classical works |
| 1280-blackhole-probe1 | 20261127-195329 | 10 | on / on | blocked | forgotten | 1 (both sides) | hybrid recovers in ~7.2 s, still X25519MLKEM768 |
| 1280-blackhole-probe2 | 20261127-195830 | 10 | on / on | blocked | forgotten | 2 (both sides) | hybrid recovers in ~3.6 s, still X25519MLKEM768 |

The two probe labels lack the `frag` prefix by mistake; they belong to this set.

### Resumption series (2026-11-29)

| Label | Time stamp | Runs/config | MTU | netem | Script | Result |
|---|---|---|---|---|---|---|
| resume | 20261129-143602 | 30 | 1500 | none | v6, `-P` | every run resumed; hybrid adds the same +1,178 / +1,056 bytes as a full handshake |

Server for this series: `s_server` **without** `-num_tickets 0`, so it sends
session tickets. `-P`: before each measured handshake, an unmeasured full
handshake saves a ticket; the measured handshake resumes it, and counts as ok only
if `s_client` reports `Reused`. TLS 1.3 resumption (psk_dhe_ke) still carries the
key shares, so the hybrid cost remains; only the certificate is left out.

Other experiments have their own folders and logs: `../interop/`, `../certs/`
(certificate series, also made with `measure-kali.sh`), `../cpu/`.

Server-side captures (taken inside `pqsrv` with
`sudo ip netns exec pqsrv tcpdump -i pqs0 -c 300`, roughly the first 20
handshakes of each series) are in `../captures/`:
`router-df-server.pcap` (frag1280-df), `router-df-cached-server.pcap`
(frag1280-df-cached), `router-nodf-server.pcap` (frag1280-nodf). They show what
Kali cannot see: the server's oversized packets, the ICMP "fragmentation needed"
from pqmid, and the client's fragments arriving.

## Superseded series (`superseded/`, not used in the report)

| Label | Time stamp | Conditions | Why superseded |
|---|---|---|---|
| delay25 | 20261126-171506 | Kali delay 25ms | Delay on Kali happens before the capture point on Kali, so it is invisible in rtt_ms and only partly visible in hs_ms. |
| delay25-loss1 | 20261126-172127 | Kali delay 25ms + loss 1%; Fedora loss 1% | Same capture-point problem; 1% loss hit too few handshakes; v1 byte counts wrong under loss. |
| delay25 | 20261126-181333 | Fedora delay 25ms | Valid conditions, but recorded with v1 (no client_ms). Repeated as 184847. |
| delay25-sloss5 | 20261126-181727 | Fedora delay 25ms + loss 5% | Valid conditions, v1. Repeated as 185212. |
| delay25-closs5 | 20261126-183005 | Kali loss 5%; Fedora delay 25ms | v1 has no client_ms, which client-side loss needs. Repeated as 190603. |
| frag1280-blackhole | 20261127-190936 | as 192759 | s_server serves one connection at a time; a timed-out hybrid connection stayed half-open (unsent ClientHello queued ahead of its close) and blocked later handshakes, so 4 of 5 classical runs failed too. Fixed in v5 (`-F` resets leftover connections with `ss -K`). Repeated as 192759. |

## Script versions

- **v1**: byte and segment counts taken from captured frames, leaving out
  retransmitted copies. Wrong when a segment is lost before the capture point.
- **v2**: counts from TCP sequence numbers (correct under loss); adds `client_ms`.
  Its summary silently left out handshakes whose timing could not be found.
- **v3** (final): tshark reassembles out-of-order segments, so a flight whose
  first segment was lost can still be decrypted; if the client Finished cannot be
  decrypted, the client's first data after the ClientHello (CCS + Finished) marks
  its time; `-R` re-analyses saved captures; the summary reports missing values.
  All 2026-11-26 series were re-analysed with v3.
- **v4**: `-s` server address, `-F` forget the learned path MTU (`ip route flush
  cache`) before every handshake; ICMP captured from any source.
- **v5**: with `-F`, also resets leftover connections to the server after each
  handshake (`ss -K`), because `s_server` handles one connection at a time.
- **v6**: `-P` resumed handshakes. The `ss -K` reset is limited to the TLS port
  (`dport = :<port>`); before, it matched every connection to the server address
  and could close an SSH session to Fedora.
- **v7**: `-C cafile` verifies the server's certificate chain (used for the
  certificate series in `../certs/`).

## Known limits

- The capture runs on Kali, after Kali's own netem queue. Client packets dropped
  by netem on Kali are never captured, so under client-to-server loss `hs_ms` and
  `conn_ms` can start late. A lost single-segment ClientHello (classical,
  hybrid-only) is invisible, while hybrid-default's second segment exposes the
  wait. For client-side loss, compare `client_ms` instead.
- `client_ms` is the wall-clock time of the whole `s_client` run and includes
  about 40 ms of process start-up and connection close. Use it to compare
  configurations, not as an absolute handshake time.
- The server flight varies by 1-2 bytes between runs because ECDSA signatures
  vary in length.
- In the router series, packets dropped by a router before reaching Kali (the
  server's oversized packets) are not in Kali's captures; `ch_segs`/`sf_segs`
  count every distinct segment attempted, so a dropped oversized segment plus
  its smaller replacements count separately. Server-side evidence is in the
  pcaps listed above.
- 100 runs per configuration are enough to compare medians, but not to detect
  differences of a few percent in how often handshakes are slow.
