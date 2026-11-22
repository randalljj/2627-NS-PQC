# Post-Quantum TLS Lab: Topic 12, Assignment 2

This lab compares classical TLS 1.3 key exchange (X25519) with hybrid post-quantum
key exchange (X25519MLKEM768) between two VirtualBox VMs on an isolated network:

- **pq-client**: Kali Linux, runs `openssl s_client` and captures traffic
- **pq-server**: Fedora Server, runs `openssl s_server`

The VM images are not included. This repo holds what you need to rebuild them
the same way: ISO versions, VirtualBox settings, install choices, and two scripts
per VM (`setup-<vm>.sh` to configure, `verify-<vm>.sh` to check and record).

## Repository layout

```
README.md
kali/
  setup-kali.sh      configure the client (run once with sudo)
  verify-kali.sh     check and record the client environment
fedora/
  setup-fedora.sh    configure the server (run once with sudo)
  verify-fedora.sh   check and record the server environment
results/
  verify/            verify reports and package lists from each member
```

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

## 1. Software versions

| | Kali Linux (client) | Fedora Server (server) |
|---|---|---|
| ISO | `kali-linux-2026.3-installer-amd64.iso` | `Fedora-Server-dvd-x86_64-45-1.4.iso` |
| Release | Kali 2026.3, x86-64 | Fedora Server 45, x86-64 |
| SHA-256 | `db9cbed33edb45727d16911813c2434fcd1419585007884153be22a03b30ec2f` | `fcc0f623708ddbd7656df152510ba018bad618bfc99879e73809255fb11a48ff` |
| Kernel (as built) | 7.1.5+kali-amd64 | 7.2.11-300.fc45.x86_64 |
| OpenSSL (as built) | 3.6.3 (9 Jun 2026) | 4.0.3 (29 Sep 2026) |
| Crypto policy | n/a | DEFAULT |

Host: Windows. VirtualBox 7.2.20 r175154.

To check an ISO hash on Windows, run this in PowerShell and compare it with the table:

```powershell
Get-FileHash .\kali-linux-2026.3-installer-amd64.iso -Algorithm SHA256
```

Kali and Fedora both release updates continuously, so installing later can give
you newer packages. the setup scripts install packages without upgrading existing ones,
and the verify scripts record exact versions, so any differences show up when we compare
reports.

## 2. VirtualBox settings

| Setting | pq-client (Kali) | pq-server (Fedora) |
|---|---|---|
| VM name | `NSP-A2-Kali` | `NSP-A2-FedoraServer` |
| Type / version | Linux / Debian (64-bit) | Linux / Fedora (64-bit) |
| RAM | 8 GB | 8 GB |
| CPUs | 2 | 2 |
| Disk | 25 GB | 15 GB |
| Adapter 1 | NAT | NAT |
| Adapter 2 | Internal Network, name `pqcIntNet` | Internal Network, name `pqcIntNet` |
| Adapter 2 promiscuous mode | Deny | Deny |

- **Adapter 1 (NAT)** is only for installing packages. It is never used for tests.
- **Adapter 2 (Internal Network)** is the isolated lab link. All TLS tests and
  captures use it. The name `pqcIntNet` keeps it separate from other
  labs' VMs that may also use 172.16.10.x.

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
git clone <repo-url> pq-lab-repo
cd pq-lab-repo/kali
```

If Kali has no internet after the install (`ip -br a` shows no address on `eth0`),
run `sudo nmcli device connect eth0` once, then clone.

**Fedora:** Fedora Server may not include `git`, so copy the folder from Kali.
This works before `setup-fedora.sh` only if Fedora's lab IP is already set. Otherwise
copy the files another way, such as a USB stick or a VirtualBox shared folder.

```bash
scp -r pq-lab-repo/fedora <user>@172.16.10.1:
```

If the files went through Windows, remove Windows line endings first, or you'll
get `bash\r: bad interpreter`:

```bash
sed -i 's/\r$//' *.sh && chmod +x *.sh
```

## 5. Running the setup scripts

On each VM, **at its console** (not over SSH, because the script can briefly
restart the lab adapter), from your normal account:

```bash
sudo ./setup-kali.sh      # on Kali
sudo ./setup-fedora.sh    # on Fedora
```

If your adapter names differ from the defaults in section 2:

```bash
sudo NAT_IF=<nat-interface> LAB_IF=<lab-interface> ./setup-kali.sh
```

Log out and back in afterwards so the `wireshark` group takes effect. The script
is safe to re-run.

What it does:

| Step | Both VMs | Fedora only |
|---|---|---|
| Network | Creates `nat-<interface>` (DHCP) and `pq-lab` (static IP, no gateway, never the internet route, IPv6 off), each tied to its interface; deletes all other wired profiles | Puts `pq-lab` in firewalld zone `internal` and opens 4433/tcp there |
| Offloads | Turns off TSO, GSO and GRO on the lab interface, saved in the profile so it survives reboots | |
| Names | Sets the hostname; adds the other VM to `/etc/hosts` | |
| Packages | Installs capture tools and VirtualBox guest services; adds you to the `wireshark` group | Also `iproute-tc` and `kernel-modules-extra` (netem, for delay and loss tests) |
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
./verify-kali.sh      # on Kali
./verify-fedora.sh    # on Fedora
```

It prints PASS/FAIL checks and saves two files to `~/pq-lab/results/`:

- `verify-<host>-<time>.txt`: the report
- `packages-<host>-<time>.txt`: every installed package and version

Checks:
- lab IP present, and every profile tied to an interface
- offloads off on the lab interface
- port 4433 open (server)
- capture permissions
- ping to the other VM, and DNS through NAT
- ML-KEM and ML-DSA available in OpenSSL
- three TLS 1.3 handshakes inside the VM:
  - x25519 with an ECDSA P-256 certificate
  - X25519MLKEM768 with an ECDSA P-256 certificate
  - X25519MLKEM768 with an ML-DSA-65 certificate

Copy your reports into `results/verify/` in the repo and commit them (see
below). To compare with another member, use `diff their-report.txt your-report.txt`. Differences in
OpenSSL, kernel or crypto policy matter. Differences in timestamps don't.

### Committing reports (from Kali)

Fedora has no copy of the repo, so pull its reports over to Kali with `scp` and
commit everything from there. Run on Kali, from the repo folder:

```bash
cd ~/pq-lab-repo
mkdir -p results/verify
cp ~/pq-lab/results/*-pq-client-*.txt results/verify/
scp 'john@172.16.10.1:pq-lab/results/*-pq-server-*.txt' results/verify/
git add results/verify
git commit -m "Add verify reports for pq-client and pq-server"
git push
```

Replace `john` with your Fedora user. Keep the quotes around the `scp` source, so
the `*` is matched on Fedora, not on Kali.

Then take snapshot `02 after setup.sh`.

## 7. Smoke test between the VMs

This checks that a classical and a hybrid handshake both work over the lab
network. It is not the full measurement procedure.

**Server (Fedora):** create a test certificate once, then start the server.

```bash
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
  -keyout ~/pq-lab/certs/server.key -out ~/pq-lab/certs/server.crt \
  -subj "/CN=pq-server" -days 365
openssl s_server -accept 4433 -tls1_3 -www \
  -cert ~/pq-lab/certs/server.crt -key ~/pq-lab/certs/server.key
```

**Client (Kali), terminal 1:** start a capture on the lab interface.

```bash
tshark -i eth1 -f "tcp port 4433" -w ~/pq-lab/captures/smoke-x25519.pcapng
```

**Client (Kali), terminal 2:** connect, forcing the key exchange group.

```bash
openssl s_client -connect 172.16.10.1:4433 -tls1_3 -groups x25519 \
  -keylogfile ~/pq-lab/keys/smoke-x25519.keys -brief </dev/null
```

Stop the capture with Ctrl+C. Then repeat both steps with `X25519MLKEM768` in
place of `x25519` in the group and the file names.

**Always pass `-groups` explicitly.** OpenSSL 3.5 and later offer X25519MLKEM768
first by default, so a "classical" run without `-groups x25519` would quietly use
the hybrid.

Open a capture with its key log to decrypt the handshake:

```bash
tshark -r ~/pq-lab/captures/smoke-x25519.pcapng \
  -o tls.keylog_file:"$HOME/pq-lab/keys/smoke-x25519.keys" -Y tls
```

In the Wireshark GUI, start Wireshark from a terminal (`wireshark &`), not from the
menu, because the menu launcher runs it as root.

## 8. Troubleshooting

| Symptom | Fix |
|---|---|
| Kali boots to a text login and `findmnt -no OPTIONS /` shows `ro` | Reboot. If it keeps happening, check host disk space and the VM disk size. |
| No internet after install (`eth0` has no address) | `sudo nmcli device connect eth0`, then run `setup-kali.sh`, which makes this permanent |
| `bash\r: bad interpreter` | Windows line endings: `sed -i 's/\r$//' *.sh` |
| `sudo: unable to resolve host` | The hostname is missing from `/etc/hosts`; re-run the setup script |
| verify: "not in the wireshark group" | Log out and back in after the setup script |
| verify: "no interface has 172.16.10.x" | Check Adapter 2 is attached to the Internal Network, then `nmcli connection up pq-lab` |
| Client can ping but not connect to 4433 | Check `s_server` is running; on Fedora, `sudo firewall-cmd --zone=internal --list-ports` should show `4433/tcp` |
| Shared clipboard doesn't work on Fedora | Expected: Fedora Server has no desktop. SSH in from Kali instead. |
