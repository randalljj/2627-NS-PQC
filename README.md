# Post-Quantum TLS Lab: Topic 12, Assignment 2

This lab compares classical TLS 1.3 key exchange (X25519) with hybrid post-quantum
key exchange (X25519MLKEM768) between two VirtualBox VMs on an isolated network:

- **pq-client**: Kali Linux, runs `openssl s_client` and captures traffic
- **pq-server**: Fedora Server, runs `openssl s_server`

Every experiment measures three client configurations side by side:

| Configuration | `s_client` option | Migration state it represents |
|---|---|---|
| `classical` | `-groups x25519` | pre-migration |
| `hybrid-only` | `-groups X25519MLKEM768` | key exchange migrated, no classical fallback |
| `hybrid-default` | none (OpenSSL's default list; hybrid is negotiated) | transition: hybrid preferred, X25519 still offered |

Certificate experiments add a fourth state, **fully migrated**: hybrid key exchange
plus an ML-DSA certificate chain (section 9.6).

The VM images are not included. This repo holds what you need to rebuild the lab
and repeat the measurements: ISO versions, VirtualBox settings, install choices,
setup and verify scripts, measurement scripts, and the results with their conditions.

## Status (2026-11-29): all experiments done

| Experiment | Results |
|---|---|
| Handshake sizes, byte by byte | section 7, `results/measure/` (baseline) |
| TCP segmentation at MTU 1500 / 1280 / 1000 / 576 | `results/measure/` (mtu*) |
| Delay 25 ms, 5% loss in each direction | `results/measure/` (delay25*) |
| IP fragmentation, PMTU discovery, black hole and recovery | `results/measure/` (frag*, *probe*), `results/captures/` |
| Resumed handshakes | `results/measure/` (resume) |
| Interoperability and fallback | `results/interop/` |
| Certificates: classical chain vs ML-DSA-44/65/87 chains | `results/certs/` |
| CPU cost (`openssl speed`, both VMs) | `results/cpu/` |

Each results folder has a README listing the conditions of every series
(`results/measure/README.md`, `results/certs/README.md`, and so on).

## Repository layout

The layout follows the submission format: this README at the top, everything
else in `code/`.

```
README.md
code/
  measure-kali.sh      run repeated handshakes and capture them (Kali)
  lab-conditions.sh    set MTU, delay, loss and PMTU discovery (both VMs, sudo)
  router-fedora.sh     router with a small-MTU link inside Fedora (Fedora, sudo)
  summarize.py         median / spread tables from the results (Kali)
  interop-kali.sh      interoperability matrix: six clients x three servers (Kali)
  interop-servers-fedora.sh  the three servers for interop-kali.sh (Fedora, sudo)
  certs-fedora.sh      make classical and ML-DSA certificate chains and serve them (Fedora)
  cpu-bench.sh         openssl speed for the classical and post-quantum algorithms (both VMs)
  setup/
    setup-kali.sh      configure the client (run once with sudo)
    verify-kali.sh     check and record the client environment
    setup-fedora.sh    configure the server (run once with sudo)
    verify-fedora.sh   check and record the server environment
  results/
    verify/            verify reports and package lists from each member
    measure/           one CSV + meta file per measurement series; README.md lists conditions
    measure/superseded/  earlier attempts that were replaced (not used in the report)
    summary/           summary tables made with summarize.py
    captures/          server-side packet captures from the IP fragmentation series
    interop/           interoperability matrix (CSV, meta, server settings and logs)
    certs/             certificate series, chain sizes, public certificates; README.md
    cpu/               openssl speed output from each VM
```

**On Kali, run every command in this README from the `code/` folder**
(`cd ~/Documents/2627-NS-PQC/code`). On Fedora, run them from `~/pq-lab`.

## Run order

1. Check the ISO hashes.
2. Create both VMs in VirtualBox.
3. Install each OS, then take snapshot `01 OS install`.
4. Copy the scripts to each VM.
5. Run `sudo ./setup-kali.sh` / `sudo ./setup-fedora.sh` at each VM's console,
   then log out and back in.
6. Run `./verify-kali.sh` / `./verify-fedora.sh`. All checks should pass.
7. Take snapshot `02 after setup.sh`.
8. Commit your verify reports and compare them with the rest of the group.
9. Create the server certificate and run the smoke test (section 7).
10. Run the measurement series (section 9) and commit the results.

## 1. Software versions

| | Kali Linux (client) | Fedora Server (server) |
|---|---|---|
| ISO | `kali-linux-2026.3-installer-amd64.iso` | `Fedora-Server-dvd-x86_64-45-1.4.iso` |
| Release | Kali 2026.3, x86-64 | Fedora Server 45, x86-64 |
| SHA-256 | `db9cbed33edb45727d16911813c2434fcd1419585007884153be22a03b30ec2f` | `fcc0f623708ddbd7656df152510ba018bad618bfc99879e73809255fb11a48ff` |
| Kernel (as built) | 7.1.5+kali-amd64 | 7.2.11-300.fc45.x86_64 |
| OpenSSL (as built) | 3.6.3 (9 Jun 2026) | 4.0.3 (29 Sep 2026) |
| Crypto policy | n/a | DEFAULT |
| Legacy test client | OpenSSL 3.0 from `debian:bookworm-slim` in Docker (built by `interop-kali.sh`) | |

Host: Windows workstation (AMD Ryzen 7 7800X3D), VirtualBox 7.2.20 r175154.
Hyper-V is enabled on the host (for WSL2), so VirtualBox runs on its Hyper-V
backend. This affected timer precision in the VMs; see section 10.

To check an ISO hash on Windows, run this in PowerShell and compare it with the table:

```powershell
Get-FileHash .\kali-linux-2026.3-installer-amd64.iso -Algorithm SHA256
```

Kali and Fedora both release updates continuously, so installing later can give
you newer packages. The setup scripts install packages without upgrading existing
ones, and the verify scripts record exact versions, so any differences show up
when we compare reports. **Never run `apt upgrade` or `dnf upgrade` on the lab
VMs**: it would replace the OpenSSL versions above.

## 2. VirtualBox settings

| Setting | pq-client (Kali) | pq-server (Fedora) |
|---|---|---|
| VM name | `NSP-A2-Kali` | `NSP-A2-FedoraServer` |
| Type / version | Linux / Debian (64-bit) | Linux / Fedora (64-bit) |
| RAM | 8 GB | 8 GB |
| CPUs | 4 | 2 |
| Disk | 25 GB | 15 GB |
| Adapter 1 | NAT | NAT |
| Adapter 2 | Internal Network, name `pqcIntNet` | Internal Network, name `pqcIntNet` |
| Adapter 2 promiscuous mode | Deny | Deny |

- **Adapter 1 (NAT)** is only for installing packages. It is never used for tests.
- **Adapter 2 (Internal Network)** is the isolated lab link. All TLS tests and
  captures use it. The name `pqcIntNet` keeps it separate from other labs' VMs
  that may also use 172.16.10.x.

| | pq-client | pq-server |
|---|---|---|
| NAT interface | `eth0`, DHCP (10.0.2.15) | `enp0s3`, DHCP (10.0.2.15) |
| Lab interface | `eth1`, 172.16.10.2/24 | `enp0s8`, 172.16.10.1/24 |
| Lab gateway / DNS | none | none |
| TLS test port | n/a | 4433/tcp, open on the lab interface only |

## 3. Installing the OS

**Both VMs:**
- Leave the domain name blank. The lab doesn't use DNS.
- The hostname doesn't matter, because the setup script sets it.
- Give your user account `sudo` rights.
- After installing, remove the ISO from the virtual optical drive
  (Settings → Storage).

**Kali:**
- Make sure the NAT adapter is connected during the install, and answer **Yes**
  to "Use a network mirror". If the installer has no network, it skips the mirror
  and apt ends up with no package sources. `setup-kali.sh` detects that and adds
  the official `kali-rolling` source, but the install is cleaner with the mirror.
- On Software selection, keep the default desktop (Xfce) ticked.
- If the first boot drops to a text login and `findmnt -no OPTIONS /` shows `ro`,
  reboot once. This happened on our first boot and a reboot fixed it.

**Fedora Server:**
- On the user creation screen, tick "Make this user administrator".
- There is no desktop. Work at the console, or SSH in from Kali once
  `setup-fedora.sh` has run: `ssh <user>@172.16.10.1`.

Take snapshot `01 OS install` on each VM, ideally with the VM powered off.

## 4. Getting the scripts onto the VMs

**Kali:** clone the repo.

```bash
cd ~/Documents
git clone https://github.com/randalljj/2627-NS-PQC.git
cd 2627-NS-PQC/code
```

If Kali has no internet after the install (`ip -br a` shows no address on `eth0`),
run `sudo nmcli device connect eth0` once, then clone.

**Fedora:** Fedora Server may not include `git`, so copy the Fedora scripts from
Kali. All commands on Fedora in this README are run from `~/pq-lab`. This works
before `setup-fedora.sh` only if Fedora's lab IP is already set; otherwise copy
the files another way, such as a USB stick or a VirtualBox shared folder.

```bash
ssh <user>@172.16.10.1 'mkdir -p ~/pq-lab'
scp setup/setup-fedora.sh setup/verify-fedora.sh lab-conditions.sh router-fedora.sh \
    interop-servers-fedora.sh certs-fedora.sh cpu-bench.sh <user>@172.16.10.1:pq-lab/
```

Kali does not run an SSH server, so always copy files between the VMs from Kali:
`scp <file> <user>@172.16.10.1:...` to send, `scp '<user>@172.16.10.1:<path>' .`
to fetch.

If the files went through Windows, remove Windows line endings first, or you'll
get `bash\r: bad interpreter`:

```bash
sed -i 's/\r$//' *.sh && chmod +x *.sh
```

## 5. Running the setup scripts

On each VM, **at its console** (not over SSH, because the script can briefly
restart the lab adapter), from your normal account:

```bash
sudo ./setup/setup-kali.sh      # on Kali, from code/
sudo ./setup-fedora.sh          # on Fedora, from ~/pq-lab
```

If your adapter names differ from the defaults in section 2:

```bash
sudo NAT_IF=<nat-interface> LAB_IF=<lab-interface> ./setup/setup-kali.sh
```

Log out and back in afterwards so the `wireshark` group takes effect. The script
is safe to re-run.

What it does:

| Step | Both VMs | Fedora only |
|---|---|---|
| Network | Creates `nat-<interface>` (DHCP) and `pq-lab` (static IP, no gateway, never the internet route, IPv6 off), each tied to its interface; deletes all other wired profiles | Puts `pq-lab` in firewalld zone `internal` and opens 4433/tcp there |
| Offloads | Turns off TSO, GSO and GRO on the lab interface, saved in the profile so it survives reboots | |
| Names | Sets the hostname; adds the other VM to `/etc/hosts` | |
| Packages | Installs capture tools and VirtualBox guest services without upgrading anything; adds you to the `wireshark` group | Also `iproute-tc` and `kernel-modules-extra` (netem, for delay and loss tests) |
| Kali only | Adds the `kali-rolling` apt source if none is configured; installs `curl` and `docker.io` (for the interoperability tests) and starts Docker | |
| Folders | Creates `~/pq-lab/{captures,certs,keys,results}`; `keys/` is private | |

**Why offloads are off:** with segmentation offload on, the capture shows large
"segments" that the network card splits up later, so segment counts and sizes
would not match what actually crossed the wire.

**Why every profile is tied to an interface:** NetworkManager's automatic
"Wired connection" profiles are not tied to an interface. During our build, one
took the lab adapter at boot and left the NAT adapter with nothing.

## 6. Verifying and comparing

Run as your normal user (no sudo):

```bash
./setup/verify-kali.sh      # on Kali, from code/
./verify-fedora.sh          # on Fedora, from ~/pq-lab
```

It prints PASS/FAIL checks and saves two files to `~/pq-lab/results/`:

- `verify-<host>-<time>.txt`: the report
- `packages-<host>-<time>.txt`: every installed package and version

Checks:
- records vCPUs, RAM, virtualization type and clock source
- lab IP present, and every profile tied to an interface
- offloads off on the lab interface
- port 4433 open (server)
- capture permissions
- client only: apt has a package source, `curl` and Docker installed, Docker running
- ping to the other VM, and DNS through NAT
- ML-KEM and ML-DSA available in OpenSSL
- three TLS 1.3 handshakes inside the VM:
  - x25519 with an ECDSA P-256 certificate
  - X25519MLKEM768 with an ECDSA P-256 certificate
  - X25519MLKEM768 with an ML-DSA-65 certificate

Copy your reports into `results/verify/` and commit them. To compare with another
member, use `diff their-report.txt your-report.txt`. Differences in OpenSSL,
kernel or crypto policy matter. Differences in timestamps don't.

```bash
cd ~/Documents/2627-NS-PQC/code
mkdir -p results/verify
cp ~/pq-lab/results/*-pq-client-*.txt results/verify/
scp '<user>@172.16.10.1:pq-lab/results/*-pq-server-*.txt' results/verify/
git add results/verify && git commit -m "Add verify reports" && git push
```

Keep the quotes around the `scp` source, so the `*` is matched on Fedora, not on
Kali. Then take snapshot `02 after setup.sh`.

## 7. Server certificate and smoke test

**Server (Fedora):** create the test certificate once. Every experiment except the
certificate series (section 9.6) uses it.

```bash
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
  -keyout ~/pq-lab/certs/server.key -out ~/pq-lab/certs/server.crt \
  -subj "/CN=pq-server" -days 365
```

**Smoke test.** On Fedora, start a server; on Kali, connect once per group:

```bash
# Fedora
openssl s_server -accept 4433 -tls1_3 -www \
  -cert ~/pq-lab/certs/server.crt -key ~/pq-lab/certs/server.key
# Kali
openssl s_client -connect 172.16.10.1:4433 -tls1_3 -groups x25519 -brief </dev/null
openssl s_client -connect 172.16.10.1:4433 -tls1_3 -groups X25519MLKEM768 -brief </dev/null
```

The first should report `Peer Temp Key: X25519`, the second
`Negotiated TLS1.3 group: X25519MLKEM768`.

**Always pass `-groups` explicitly.** OpenSSL 3.5 and later offer X25519MLKEM768
first by default, so a "classical" run without `-groups x25519` would quietly use
the hybrid.

**What the handshake sizes consist of** (from decrypted captures, 2026-11-26):

| Client configuration | ClientHello (TCP bytes) | Server's first flight (TCP bytes) |
|---|---|---|
| classical | 224 | 754-756 |
| hybrid-only | 1,402 | 1,809-1,812 |
| hybrid-default | 1,458 | 1,809-1,812 |

- Hybrid-only vs classical ClientHello: +1,184 bytes of key share, minus the
  6-byte `ec_point_formats` extension, which OpenSSL leaves out when no classical
  EC group is offered: +1,178.
- Hybrid-default vs hybrid-only: +56 = 36 (an extra X25519 key share) + 14
  (8 groups listed instead of 1) + 6 (`ec_point_formats` kept).
- Server flight: +1,088 bytes of key share, minus 32 bytes because in the
  classical run EncryptedExtensions carries a 13-group `supported_groups` list
  (x25519 is not the server's first preference).
- The server flight varies by 1-2 bytes because ECDSA signatures vary in length.

To decrypt a capture yourself, give tshark the key log written by `s_client`:

```bash
tshark -r <capture>.pcapng -o tls.keylog_file:<keys file> -Y tls
```

Start the Wireshark GUI from a terminal (`wireshark &`), not from the menu,
because the menu launcher runs it as root.

## 8. Measurement tools

| Script | Runs on | What it does |
|---|---|---|
| `measure-kali.sh` | Kali, normal user | Runs the three configurations in random order each round (default 30 rounds). For every handshake it captures the lab interface, saves the key log, and writes one CSV row: ClientHello and server-flight bytes and segments, round-trip and handshake times, retransmissions, IP fragments, ICMP errors, largest packet, DF flag, wall-clock time. `-l label`, `-n runs`, `-s server address`, `-F` (forget the learned path MTU and reset leftover connections before each handshake; run `sudo -v` first), `-P` (measure resumed handshakes), `-C rootfile` (verify the server's certificate chain), `-R csv` (re-analyse saved captures). `./measure-kali.sh -h` shows all options and columns. |
| `lab-conditions.sh` | both VMs, sudo | `show`, `reset`, `set [mtu N] [delay D] [jitter J] [loss L]`, `pmtud on\|off`. Delay and loss apply to packets the VM sends. Changes last until reboot or `reset`. |
| `router-fedora.sh` | Fedora, sudo | Builds a router path inside Fedora for the IP fragmentation tests (section 9.3): `up [mtu N]`, `down`, `mtu N`, `df on\|off`, `icmp block\|allow`, `flush on\|off`, `server`, `show`. Nothing survives a reboot. |
| `interop-kali.sh` | Kali, normal user (`sudo -v` first) | Every client against every server (section 9.5): records the negotiated group, HelloRetryRequest, alerts and ClientHello size from the capture, and prints a client x server matrix. `-n runs` (default 5), `-L` (leave out the Docker legacy client). |
| `interop-servers-fedora.sh` | Fedora, sudo | `start`, `stop`, `status`: three `s_server`s with different group policies on ports 4433-4435; opens 4434-4435 in the firewall until reboot. |
| `certs-fedora.sh` | Fedora, normal user | `make` (four chains and a size table), `serve <chain>` (s_server on 4433 with that chain), `stop`, `status`, `sizes` (section 9.6). |
| `cpu-bench.sh` | both VMs, normal user | `openssl speed` for X25519, ML-KEM-512/768/1024, ECDSA P-256/P-384, RSA-4096, ML-DSA-44/65/87, single thread. `-s seconds` (default 3). |
| `summarize.py` | Kali | Median, interquartile range, 90th percentile, slow-run and retransmission counts per configuration, as a Markdown table. `-m hs_ms\|conn_ms\|rtt_ms\|client_ms`, `-o file.csv`. |

Output of `measure-kali.sh` goes to `~/pq-lab/results/measure-<label>-<time>.csv`
and `.meta.txt`, with captures in `~/pq-lab/captures/<label>-<time>/` and key logs
in `~/pq-lab/keys/<label>-<time>/`. Keep the captures: `-R` needs them.

## 9. Running the experiments

### 9.1 Direct server

On Fedora, keep this running for the series in 9.2. `-num_tickets 0` stops the
post-handshake session tickets, so only the handshake is measured:

```bash
openssl s_server -accept 4433 -tls1_3 -www -num_tickets 0 \
  -cert ~/pq-lab/certs/server.crt -key ~/pq-lab/certs/server.key
```

### 9.2 Segmentation, delay and loss

Before each series, set the condition on the VM(s) named, check it with
`sudo ./lab-conditions.sh show`, and run `measure-kali.sh` on Kali.

**Before any series with a delay, check that the delay is steady.** From Kali,
`ping -c 40 -i 0.25 172.16.10.1` should show about 25.5 ms on every line. If the
times jump around (we saw 26-235 ms), see section 10.
Run `sudo ./lab-conditions.sh reset` on both VMs afterwards.

| Series | Condition | Kali command |
|---|---|---|
| baseline | none | `./measure-kali.sh -l baseline` |
| mtu1280, mtu1000, mtu576 | `set mtu N` on **both** VMs | `./measure-kali.sh -l mtu1280` |
| delay25 | `set delay 25ms` on **Fedora** | `./measure-kali.sh -l delay25` |
| delay25-sloss5 | `set delay 25ms loss 5%` on Fedora | `./measure-kali.sh -n 100 -l delay25-sloss5` |
| delay25-closs5 | `set delay 25ms` on Fedora, `set loss 5%` on Kali | `./measure-kali.sh -n 100 -l delay25-closs5` |

Put delay on Fedora, not Kali: Kali's capture sees packets after Kali's own netem
queue, so delay added on Kali is hidden from the timings. For loss on Kali, compare
`client_ms`: packets Kali drops before sending never appear in its capture.

### 9.3 IP fragmentation through a router

Kali and the server cannot cause IP fragmentation on their own: each tells the
other the largest segment it can receive, so neither sends a packet too big for
its own link. Fragmentation needs a router onto a smaller link. `router-fedora.sh`
builds that inside Fedora with two network namespaces:

```
Kali 172.16.10.2 --MTU 1500-- Fedora 172.16.10.1 (router 1)
                                 |  bottleneck link, MTU 1280
                              namespace pqmid (router 2)
                                 |  MTU 1500
                              namespace pqsrv: test server 10.99.2.2
```

Both ends keep MTU 1500, so Kali's oversized packets meet the small link at
Fedora, and the server's at pqmid. With Don't Fragment (DF) set, the router drops
the packet and returns ICMP "fragmentation needed" (PMTU discovery); with DF
clear, it splits the packet into IP fragments.

**Set up** (Fedora windows 1 and 2, then Kali):

```bash
# Fedora, window 1
sudo ./router-fedora.sh up                  # bottleneck MTU 1280
sudo ./lab-conditions.sh set delay 25ms
sudo ./router-fedora.sh flush on
# Fedora, window 2 (leave running; restart it after every "df" change)
sudo ./router-fedora.sh server
# Kali
sudo ip route add 10.99.2.0/24 via 172.16.10.1 dev eth1
ping -c 2 -M do -s 1400 10.99.2.2           # expect "Frag needed and DF set (mtu = 1280)"
```

**Series** (run `sudo -v` on Kali before each `-F` run):

| Series | Fedora | Kali |
|---|---|---|
| frag1280-df | (as set up) | `./measure-kali.sh -s 10.99.2.2 -F -l frag1280-df` |
| frag1280-df-cached | `flush off` | `./measure-kali.sh -s 10.99.2.2 -l frag1280-df-cached` |
| frag1280-nodf | `df off`, restart server, `flush on` | `sudo ./lab-conditions.sh pmtud off`, then `./measure-kali.sh -s 10.99.2.2 -F -l frag1280-nodf` |
| frag1280-blackhole | `df on`, restart server, `icmp block` | `sudo ./lab-conditions.sh pmtud on`, then `./measure-kali.sh -s 10.99.2.2 -F -n 5 -l frag1280-blackhole` |
| frag1280-blackhole-probe1 / -probe2 | `sudo ip netns exec pqsrv sysctl -w net.ipv4.tcp_mtu_probing=1` (or `=2`) | `sudo sysctl -w net.ipv4.tcp_mtu_probing=1` (or `=2`), then `./measure-kali.sh -s 10.99.2.2 -F -n 10 -l frag1280-blackhole-probe1` |

`ip_frags`, `icmp_unreach`, `max_ip_len` and `client_df` are in the CSV but not in
the printed summary:

```bash
awk -F, 'NR>1 {print $2, "icmp="$16, "max_ip="$17, "frags="$15, "df="$18}' <csv> | sort | uniq -c
```

Kali cannot see the server's oversized packets (they are dropped at pqmid). To
record the server's side, capture inside its namespace during a series:

```bash
sudo ip netns exec pqsrv tcpdump -i pqs0 -c 300 -w ~/pq-lab/captures/router-<series>-server.pcap
```

**Clean up:**

```bash
# Fedora
sudo ip netns exec pqsrv sysctl -w net.ipv4.tcp_mtu_probing=0
sudo ./router-fedora.sh icmp allow
sudo ./router-fedora.sh down
sudo ./lab-conditions.sh reset
# Kali
sudo sysctl -w net.ipv4.tcp_mtu_probing=0
sudo ./lab-conditions.sh reset
sudo ip route del 10.99.2.0/24
```

### 9.4 Resumed handshakes

Start the Fedora server **without** `-num_tickets 0`, so it sends session tickets:

```bash
openssl s_server -accept 4433 -tls1_3 -www \
  -cert ~/pq-lab/certs/server.crt -key ~/pq-lab/certs/server.key
```

Then on Kali: `./measure-kali.sh -P -l resume`. Before each measured handshake,
an unmeasured full handshake saves a ticket; the measured one resumes it and only
counts if `s_client` reports `Reused`.

### 9.5 Interoperability and fallback

Six clients against three servers with different key-exchange policies:

| Server (Fedora) | Port | Groups |
|---|---|---|
| default | 4433 | OpenSSL 4.0 default (prefers X25519MLKEM768) |
| pq-only | 4434 | X25519MLKEM768 only |
| classical | 4435 | x25519 only |

Clients: OpenSSL 3.6 with `x25519` only, with `X25519MLKEM768` only, with its
default list, and with both groups but a key share for the hybrid only
(`-groups '*X25519MLKEM768:x25519'`); `curl`; and OpenSSL 3.0 from Debian 12 in
Docker, which has no ML-KEM at all.

```bash
# Fedora (stop any other s_server first)
sudo ./interop-servers-fedora.sh start
# Kali
sudo -v
./interop-kali.sh
# Fedora, afterwards
sudo ./interop-servers-fedora.sh stop
```

The first run builds the Docker image `pqlab-legacy-ossl30`, which needs internet
through the NAT adapter. Copy `~/pq-lab/results/interop-<time>.*` from Kali and
`interop-server*` from Fedora's `~/pq-lab/results/` into `results/interop/`.

### 9.6 Certificates

Four chains (root CA, intermediate CA, server certificate), made on Fedora:
`classical` (Assignment 1 Table IX: RSA-4096 root, ECDSA P-384 intermediate,
ECDSA P-256 server certificate) and `mldsa44`, `mldsa65`, `mldsa87` (that ML-DSA
parameter set at every level). The server sends the server certificate and the
intermediate, not the root.

```bash
# Fedora
./certs-fedora.sh make                     # once; prints and saves the size table
sudo ./lab-conditions.sh set delay 25ms    # then check the delay with ping (9.2)
# Kali: fetch the four roots once
mkdir -p ~/pq-lab/certs/roots
for c in classical mldsa65 mldsa44 mldsa87; do
  scp <user>@172.16.10.1:pq-lab/certs/$c/root.crt ~/pq-lab/certs/roots/$c.crt
done
```

For each chain (stop any other `s_server` first):

```bash
# Fedora
./certs-fedora.sh serve mldsa65
# Kali
./measure-kali.sh -l cert-mldsa65-d25 -C ~/pq-lab/certs/roots/mldsa65.crt
```

Afterwards: `./certs-fedora.sh stop` and `sudo ./lab-conditions.sh reset` on
Fedora. Results and conditions: `results/certs/README.md`.

### 9.7 CPU cost

On each VM, with nothing else running: `./cpu-bench.sh` (about 2 minutes). Output
goes to `~/pq-lab/results/cpu-<host>-<time>.txt`; copy both files into
`results/cpu/`. Run it at the Fedora console rather than over SSH if Fedora shows
soft lockups (section 10).

### 9.8 Re-analysis, summaries and committing

```bash
./measure-kali.sh -R ~/pq-lab/results/measure-<label>-<time>.csv   # writes .reanalysed.csv
./summarize.py -m hs_ms <csv files>                                  # Markdown table
```

Copy each series' `.csv`, `.reanalysed.csv` (if any) and `.meta.txt` into
`results/measure/`, add a row for it to `results/measure/README.md`, and commit.
Server-side captures are fetched from Fedora with
`scp '<user>@172.16.10.1:pq-lab/captures/router-*.pcap' results/captures/`.

## 10. Troubleshooting

| Symptom | Fix |
|---|---|
| Kali boots to a text login and `findmnt -no OPTIONS /` shows `ro` | Reboot. If it keeps happening, check host disk space and the VM disk size. |
| No internet after install (`eth0` has no address) | `sudo nmcli device connect eth0`, then run `setup-kali.sh`, which makes this permanent |
| `bash\r: bad interpreter` | Windows line endings: `sed -i 's/\r$//' *.sh` |
| `sudo: unable to resolve host` | The hostname is missing from `/etc/hosts`; re-run the setup script |
| verify: "not in the wireshark group" | Log out and back in after the setup script |
| verify: "no interface has 172.16.10.x" | Check Adapter 2 is attached to the Internal Network, then `nmcli connection up pq-lab` |
| Client can ping but not connect to 4433 | Check `s_server` is running; on Fedora, `sudo firewall-cmd --zone=internal --list-ports` should show `4433/tcp` |
| `scp` from Fedora to Kali: "Connection refused" | Kali runs no SSH server. Run `scp` on Kali instead and pull the files. |
| `measure-kali.sh -F`: "sudo password expired" | Run `sudo -v` and start the series again |
| After a failed handshake, later handshakes also time out | `s_server` serves one connection at a time and a half-open connection is blocking it. `measure-kali.sh -F` resets these automatically; by hand: `sudo ss -K dst <server address>` on Kali. |
| DF change has no effect (e.g. 552-byte packets instead of fragments) | Restart the server: connections inherit DF from the listening socket. |
| Shared clipboard doesn't work on Fedora | Expected: Fedora Server has no desktop. SSH in from Kali instead. |
| `apt install` on Kali: "has no installation candidate" / no sources | The installer skipped the network mirror. Re-run `setup-kali.sh`, or add `deb http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware` to `/etc/apt/sources.list`, then `sudo apt update`. Install with `--no-upgrade`; never `apt upgrade`. |
| `interop-kali.sh`: "docker not found" | `sudo apt install -y --no-upgrade docker.io && sudo systemctl enable --now docker`, or run with `-L` to leave out the legacy client |
| SSH session to Fedora drops during a run | Fixed in `measure-kali.sh` v6 and `interop-kali.sh`: the connection reset (`ss -K`) is now limited to the TLS port. Update the scripts if you have older copies. |
| Delay is erratic: ping with a 25 ms delay shows 26-235 ms, timings far too slow, SYNs resent after ~1 s, `tc -s qdisc` shows 0 dropped but packets still queued | The VM's timer is firing late (VirtualBox on a Hyper-V host; dmesg may show `clocksource: Watchdog remote CPU 1 read timed out`). Power the Fedora VM off, set Processors to 1, start it, then power off and set 2 again. Check with ping before measuring. Running Fedora with 1 CPU also works: `s_server` uses one. |
| Fedora: `watchdog: BUG: soft lockup - CPU#1 stuck` during `cpu-bench.sh` | Same Hyper-V scheduling problem. Reset the VM and run the benchmark at the Fedora console, or give Fedora 1 CPU. |
| `certs-fedora.sh serve` / `interop-servers-fedora.sh start`: port in use | Another `s_server` is still running. Stop it (Ctrl+C, `./certs-fedora.sh stop` or `sudo ./interop-servers-fedora.sh stop`). |
| Certificate series: every run ok=0 | The `-C` root does not match the chain being served, or the roots were fetched before `make` recreated the chains. Fetch the roots again. |
