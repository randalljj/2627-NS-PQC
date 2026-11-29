# Certificate experiment (2026-11-29)

Question: how much do post-quantum (ML-DSA) certificate chains add to the TLS 1.3
server flight, and does the flight still fit in TCP's initial congestion window
(10 segments x 1448 bytes = 14,480 bytes), as predicted in Assignment 1?

## Setup
- Chains made on Fedora with `certs-fedora.sh make` (OpenSSL 4.0.3). Each chain is
  root CA -> intermediate CA -> server certificate `pq-server`; the server sends the
  server certificate and the intermediate (`s_server -cert_chain`), not the root.
  - `classical`: Assignment 1 Table IX chain, RSA-4096 root, ECDSA P-384 intermediate,
    ECDSA P-256 server certificate
  - `mldsa44`, `mldsa65`, `mldsa87`: the same ML-DSA parameter set at all three levels
- Sizes of every certificate: `cert-sizes.txt`. Public certificates: `chains/<chain>/`
  (private keys are not in the repository).
- Server: `./certs-fedora.sh serve <chain>` (`s_server -tls1_3 -www -num_tickets 0`),
  log in `cert-server-<chain>.log`.
- Condition: 25 ms delay on Fedora (`sudo ./lab-conditions.sh set delay 25ms`),
  MTU 1500, no loss.
- Client: `./measure-kali.sh -l cert-<chain>-d25 -C ~/pq-lab/certs/roots/<chain>.crt`,
  30 runs x 3 configurations (classical, hybrid-only, hybrid-default). `-C` makes the
  client verify the chain (root, host name pq-server); every run verified.

## Series

| File | Chain | Notes |
|---|---|---|
| measure-cert-classical-d25-20261129-163118 | classical | clean |
| measure-cert-mldsa65-d25-20261129-163511 | mldsa65 | clean |
| measure-cert-mldsa44-d25-20261129-163843 | mldsa44 | clean |
| measure-cert-mldsa87-d25-20261129-164244 | mldsa87 | clean |

## Results (mean hs_ms; server flight bytes / segments)

| Chain | classical | hybrid-only | hybrid-default | Round trips for the server flight |
|---|---|---|---|---|
| classical | 28.24 ms; 1,875 B / 2 | 28.47 ms; 2,931 B / 3 | 28.47 ms; 2,931 B / 3 | 1 |
| mldsa44 | 28.17 ms; 10,899 B / 8 | 28.40 ms; 11,955 B / 9 | 28.35 ms; 11,955 B / 9 | 1 |
| mldsa65 | 53.95 ms; 14,846 B / 12 | 53.82 ms; 15,902 B / 12 | 53.94 ms; 15,902 B / 12 | 2 |
| mldsa87 | 54.41 ms; 20,081 B / 15 | 54.70 ms; 21,137 B / 15 | 55.09 ms; 21,137 B / 15 | 2 |

No retransmissions in any of the 360 handshakes; rtt_ms 25.5-30.6 ms throughout.

## Superseded (superseded/)
The first attempt at all four series (15:27-15:45 UTC) and three diagnostic runs
(delay25-check, delay25-check2, cert-classical-check) are kept for reference but are
not valid timing data. The 25 ms netem delay on Fedora was releasing packets late
(ping 26-235 ms, packets left in the netem queue after the run, netem dropped 0).
Cause: the Fedora VM's second vCPU was not being scheduled promptly (dmesg:
"clocksource: Watchdog remote CPU 1 read timed out"); the Windows host runs Hyper-V
(for WSL2), so VirtualBox uses the Hyper-V backend, whose timers are less precise.
Fix: power the Fedora VM off, set 1 CPU, start it, then set 2 CPUs again. After that
ping with the delay was steady and the series above were rerun. Their sizes and
segment counts are identical to the superseded runs; only the timing changed.
Before any delay series, check with `ping -c 40 -i 0.25 172.16.10.1` that every
reply is about 25.5 ms.
