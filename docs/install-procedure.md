---
title: "Home Lab — Install and Deployment Procedure"
subtitle: "Rebuild the lab from bare metal to a monitored GPU Kubernetes cluster, step by step"
author: "Athman Benhamena"
date: "Revision 1.3 — 9 December 2026 — companion to the Architecture document rev 1.9"
---

# 0. How to Use This Procedure

This document rebuilds the whole lab in the order it must be done. The values are the as-built values of 8 December 2026 (see the Architecture document, rev 1.8, for the reasons behind each choice).

**Rules used in every step**

1. **Every command block names the machine it runs on** in its heading (`▶ eagle`, `▶ storage-01`, `▶ ubnvme`) and starts with a hostname guard:

    ```bash
    if [ "$(hostname)" = "storage-01" ]; then
      # commands
    else echo "STOP: wrong node, run this on storage-01"; fi
    ```

    On the wrong machine nothing runs and the block prints `STOP`. Commands ran on the wrong node several times while the lab was built; an earlier one-line form (`[ … ] || echo STOP`) only printed a warning and let the rest of the block run, so every block now uses this form.

2. **No placeholders.** Where eagle and storage-01 need different values, there are two blocks with the exact values. Never type text in `< >` literally.
3. **Secrets are never typed on the command line or pasted into chats.** Passwords are read with `read -s`; tokens and webhook URLs are written to files with mode 600 (`~/.secrets/`) and reach Kubernetes as secrets. Credential pages (Slack apps) are never captured in screenshots.
4. **Verify before moving on.** Each step ends with a *Check* block and the expected result.
5. Run blocks as the user `athman` (UID 1000 on every machine), with `sudo` where shown.

**Order of the phases**

| Phase | What | Machines |
| :--- | :--- | :--- |
| 1 | Operating system, base packages, names | all |
| 2 | Host networking (stable names, NetworkManager) | eagle, storage-01 |
| 3 | ConnectX-3 HCAs, InfiniBand, OpenSM | eagle, storage-01 |
| 4 | eagle GPU driver and backup disk | eagle |
| 5 | ZFS pool, datasets, NFS | storage-01, ubnvme |
| 6 | Kubernetes cluster | storage-01, eagle |
| 7 | GPU in Kubernetes | eagle, storage-01 |
| 8 | Helm, NFS CSI driver, StorageClass | storage-01 |
| 9 | Headlamp web UI | storage-01 |
| 10 | Monitoring (kube-prometheus-stack) | all |
| 11 | DCGM Exporter | storage-01 |
| 12 | Tailscale remote access | all |
| 13 | Claude Code on ubnvme | ubnvme |
| 14 | Ollama network settings, Open WebUI on Kubernetes | eagle, storage-01, ubnvme |
| 15 | Final acceptance checks | all |
| 16 | InfiniBand and RoCE bring-up, perftest baselines | eagle, storage-01 |
| 17 | Ansible: baseline and health checks | storage-01 (eagle managed) |
| 18 | Alert rules and Alertmanager → Slack | storage-01 |
| 19 | n8n with AI alert triage (gemma4) | storage-01 |

**Reference values**

| Item | eagle | storage-01 | ubnvme |
| :--- | :--- | :--- | :--- |
| Role | GPU worker | Control plane, storage, OpenSM, monitoring | Admin laptop (not a node) |
| Management IP (`mgmt0` / `enp1s0`) | `192.168.50.11` | `192.168.50.12` | `192.168.50.20` |
| Management MAC | `02:00:00:00:50:11` | `02:00:00:00:50:12` | — |
| HCA PCI address | `0000:05:00.0` | `0000:04:00.0` | — |
| Rail 0 (IB, port 1) | `ibp5s0` `10.10.10.1` | `ibp4s0` `10.10.10.2` | — |
| Port 1 GUID | `0x0002c90300000001` | `0x0002c90300000002` | — |
| Rail 1 (ETH, port 2) | `rail1` `10.10.20.1`, MAC `02:00:00:00:20:01` | `rail1` `10.10.20.2`, MAC `02:00:00:00:20:02` | — |
| Wi-Fi (Internet, default route) | `wlp7s0` | `wlp6s0` | `wlp2s0` |
| RDMA device (`-d` for perftest) | `ibp5s0` | `ibp4s0` | — |
| HCA slot | PCIe 3.0 x1 | PCIe 3.0 x1 | — |

Kubernetes ranges: pod CIDR `10.244.0.0/16`, service CIDR `10.96.0.0/12`.

---

# 1. Operating System and Base Setup (all machines)

## 1.1 Install Ubuntu

Install **Ubuntu 26.04 LTS** on each machine:

- OS on the NVMe disk (eagle `nvme0n1`, storage-01 `nvme0n1`, ubnvme internal NVMe). **Do not touch** storage-01's SATA SSDs (`sda`, `sdb`; ZFS later) or eagle's second NVMe (`nvme1n1`, backups).
- User `athman`, hostnames exactly `eagle`, `storage-01`, `ubnvme`.
- Connect Wi-Fi during installation (it is the Internet path). Leave the 1GbE port unconfigured; Phase 2 configures it.
- Enable the OpenSSH server.

## 1.2 Base packages and updates

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop net-tools ethtool pciutils nfs-common \
  rdma-core infiniband-diags ibverbs-utils perftest docker.io prometheus-node-exporter
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop net-tools ethtool pciutils \
  rdma-core infiniband-diags ibverbs-utils perftest opensm docker.io prometheus-node-exporter \
  zfsutils-linux nfs-kernel-server python3
else echo "STOP: wrong node, run this on storage-01"; fi
```

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop nfs-common docker.io docker-compose-v2
sudo usermod -aG docker athman      # log out and in again
else echo "STOP: wrong node, run this on ubnvme"; fi
```

## 1.3 Name resolution

Add this block to `/etc/hosts` on **all three** machines, below Ubuntu's default `127.0.0.1` / `127.0.1.1` / `::1` lines. Never map a hostname to a `192.168.1.x` Wi-Fi address (Kubernetes would use it).

### ▶ eagle, storage-01 and ubnvme (same block on each)

```bash
grep -q 'Management / Kubernetes' /etc/hosts || sudo tee -a /etc/hosts >/dev/null <<'EOF'

# Management / Kubernetes
192.168.50.11    eagle
192.168.50.12    storage-01
192.168.50.20    ubnvme

# InfiniBand Rail 0 - IPoIB (10.10.10.0/24)
10.10.10.1       eagle-ib0
10.10.10.2       storage-01-ib0

# Rail 1 - Ethernet / RoCE (10.10.20.0/24)
10.10.20.1       eagle-ib1
10.10.20.2       storage-01-ib1
EOF
```

## 1.4 SSH keys (from ubnvme to the nodes)

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -t ed25519 -C "athman@ubnvme"   # set a passphrase: the laptop is portable
ssh-copy-id athman@192.168.50.11
ssh-copy-id athman@192.168.50.12
else echo "STOP: wrong node, run this on ubnvme"; fi
```

Run this after Phase 2 (the management addresses must exist). Key-only SSH (`PasswordAuthentication no`) is applied at the end, together with the firewall (open item in the Architecture document).

---

# 2. Host Networking (eagle, storage-01)

Goal: `mgmt0` and `rail1` are named by MAC, NetworkManager is the only configuration owner, only Wi-Fi has a default route.

## 2.1 Stable interface names

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
printf '[Match]\nMACAddress=02:00:00:00:50:11\n\n[Link]\nName=mgmt0\n' | sudo tee /etc/systemd/network/10-mgmt0.link
printf '[Match]\nMACAddress=02:00:00:00:20:01\n\n[Link]\nName=rail1\n'  | sudo tee /etc/systemd/network/10-rail1.link
sudo update-initramfs -u
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
printf '[Match]\nMACAddress=02:00:00:00:50:12\n\n[Link]\nName=mgmt0\n' | sudo tee /etc/systemd/network/10-mgmt0.link
printf '[Match]\nMACAddress=02:00:00:00:20:02\n\n[Link]\nName=rail1\n'  | sudo tee /etc/systemd/network/10-rail1.link
sudo update-initramfs -u
else echo "STOP: wrong node, run this on storage-01"; fi
```

`rail1` only exists after Phase 3 sets port 2 to Ethernet; the `.link` file waits for it.

## 2.2 One configuration owner

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
printf '[main]\nno-auto-default=*\n' | sudo tee /etc/NetworkManager/conf.d/no-auto-default.conf
ls /etc/netplan/
# Move away every installer file except 01-network-manager-all.yaml and NetworkManager's 90-NM-*.yaml:
[ -f /etc/netplan/00-installer-config.yaml ] && sudo mv /etc/netplan/00-installer-config.yaml /root/00-installer-config.yaml.bak
sudo netplan generate
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
printf '[main]\nno-auto-default=*\n' | sudo tee /etc/NetworkManager/conf.d/no-auto-default.conf
sudo mkdir -p /root/netplan-backup
for f in 00-installer-config.yaml 60-roce-lab.yaml; do
  [ -f /etc/netplan/$f ] && sudo mv /etc/netplan/$f /root/netplan-backup/
done
sudo netplan generate
sudo systemctl disable --now systemd-networkd.service systemd-networkd.socket
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 2.3 Management connection

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address 02:00:00:00:50:11 \
  ipv4.method manual ipv4.addresses 192.168.50.11/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10
sudo reboot
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address 02:00:00:00:50:12 \
  ipv4.method manual ipv4.addresses 192.168.50.12/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10
sudo reboot
else echo "STOP: wrong node, run this on storage-01"; fi
```

ubnvme keeps its own 1GbE profile on `enp1s0` with `192.168.50.20/24` and **no gateway** (set in the GNOME network settings or with `nmcli`, `ipv4.never-default yes`).

**Check (each node after the reboot):**

```bash
ip -br addr | grep -E 'mgmt0|wl'          # mgmt0 has 192.168.50.1x, Wi-Fi has 192.168.1.x
ip route | grep default                    # exactly one default route, via the Wi-Fi interface
nmcli con show                             # Wi-Fi, mgmt-lan, lo (rails added in Phase 3)
ping -c2 storage-01 ; ping -c2 eagle
```

---

# 3. ConnectX-3 HCAs, InfiniBand and OpenSM

Target: port 1 = InfiniBand (rail 0), port 2 = Ethernet (rail 1). Firmware stays VPI; the driver pins the type.

## 3.1 Check and set the firmware link type

`mstflint` 4.33 in Ubuntu 26.04 crashes on ConnectX-3; use 4.21 from an Ubuntu 22.04 container.

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -d 05:00.0 query" | grep LINK_TYPE
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -d 04:00.0 query" | grep LINK_TYPE
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `LINK_TYPE_P1 VPI(3)` and `LINK_TYPE_P2 VPI(3)`. If a port shows `ETH(2)` or `IB(1)`, set VPI on that node and reboot. Example for storage-01 (use `05:00.0` on eagle):

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -y -d 04:00.0 set LINK_TYPE_P1=3 LINK_TYPE_P2=3"
sudo reboot
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 3.2 Pin the port types (driver option and service)

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
echo 'options mlx4_core port_type_array=1,2' | sudo tee /etc/modprobe.d/mlx4.conf
sudo tee /etc/systemd/system/mlx4-port-types.service >/dev/null <<'EOF'
[Unit]
Description=Pin ConnectX-3 port types (P1=IB, P2=ETH)
After=systemd-modules-load.service
Before=NetworkManager.service

[Service]
Type=oneshot
Environment=DEV=/sys/bus/pci/devices/0000:05:00.0
ExecStart=/bin/sh -c 'for i in $(seq 30); do [ -e $DEV/mlx4_port1 ] && break; sleep 1; done; echo ib > $DEV/mlx4_port1 && echo eth > $DEV/mlx4_port2'

[Install]
WantedBy=multi-user.target
EOF
sudo update-initramfs -u
sudo systemctl daemon-reload && sudo systemctl enable mlx4-port-types.service
sudo reboot
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
echo 'options mlx4_core port_type_array=1,2' | sudo tee /etc/modprobe.d/mlx4.conf
sudo tee /etc/systemd/system/mlx4-port-types.service >/dev/null <<'EOF'
[Unit]
Description=Pin ConnectX-3 port types (P1=IB, P2=ETH)
After=systemd-modules-load.service
Before=NetworkManager.service

[Service]
Type=oneshot
Environment=DEV=/sys/bus/pci/devices/0000:04:00.0
ExecStart=/bin/sh -c 'for i in $(seq 30); do [ -e $DEV/mlx4_port1 ] && break; sleep 1; done; echo ib > $DEV/mlx4_port1 && echo eth > $DEV/mlx4_port2'

[Install]
WantedBy=multi-user.target
EOF
sudo update-initramfs -u
sudo systemctl daemon-reload && sudo systemctl enable mlx4-port-types.service
sudo reboot
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check (after reboot):**

```bash
cat /sys/bus/pci/devices/0000:05:00.0/mlx4_port{1,2}    # eagle: ib / eth
cat /sys/bus/pci/devices/0000:04:00.0/mlx4_port{1,2}    # storage-01: ib / eth
systemctl status mlx4-port-types.service --no-pager      # "Finished", not "Failed"
ip -br link | grep -E 'ibp|rail1'                        # ibp5s0 / ibp4s0 and rail1 exist
```

## 3.3 Rail connections

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo nmcli con add type infiniband ifname ibp5s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.1/24 ipv4.never-default yes ipv6.method disabled
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.1/24 ipv4.never-default yes ipv6.method disabled
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo nmcli con add type infiniband ifname ibp4s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.2/24 ipv4.never-default yes ipv6.method disabled
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.2/24 ipv4.never-default yes ipv6.method disabled
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check:** `nmcli con show` lists only Wi-Fi, `mgmt-lan`, `ib-rail0`, `rail1`, `lo`. `ip -br addr | grep 192.168.50` shows the management address **only on `mgmt0`**.

## 3.4 OpenSM bound to rail 0 (storage-01)

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo tee /etc/systemd/system/opensm@.service >/dev/null <<'EOF'
[Unit]
Description=OpenSM for port GUID %i
After=network.target mlx4-port-types.service

[Service]
ExecStart=/usr/sbin/opensm -g %i -p 10 -L 100 -e -f /var/log/opensm-%i.log
Restart=on-failure
TimeoutStopSec=10

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl disable --now opensm
sudo systemctl enable --now opensm@0x0002c90300000002
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check:** `systemctl status opensm@0x0002c90300000002 --no-pager` is active and its command line shows `-L 100` (the log is capped at 100 MB). Without cables the log says `SM port is down`, which is expected. Link tests are in Phase 16.

Rules for every OpenSM instance in this lab: bind it to an **InfiniBand** port GUID only, never to the Ethernet port 2; restart it after any port-type change or `mlx4` reload (the HCA reset invalidates its `umad` handle and it loops on `ERR 5404`, see troubleshooting case 12). Check that no other OpenSM unit is enabled: `ls /etc/systemd/system/*.wants/ | grep -i opensm` must list only the rail-0 instance.

---

# 4. eagle: GPU Driver and Backup Disk

## 4.1 NVIDIA driver

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo ubuntu-drivers list            # shows the recommended nvidia-driver package
sudo ubuntu-drivers install
sudo reboot
else echo "STOP: wrong node, run this on eagle"; fi
```

**Check:** `nvidia-smi` shows the RTX 3060, driver 595.x (as built: 595.112.07, CUDA 13.2).

## 4.2 Backup disk `/data`

The second NVMe (`nvme1n1`) holds backups only; it is mounted by UUID with `nofail` so a missing disk never blocks the boot.

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo mkdir -p /data
grep -q 00000000-0000-0000-0000-000000000000 /etc/fstab || \
  echo 'UUID=00000000-0000-0000-0000-000000000000  /data  ext4  defaults,noatime,nofail  0 2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload && sudo mount -a && df -h /data
else echo "STOP: wrong node, run this on eagle"; fi
```

On a brand-new disk, create the partition and filesystem first (`sudo parted /dev/nvme1n1 mklabel gpt mkpart data ext4 0% 100%`, `sudo mkfs.ext4 /dev/nvme1n1p1`), then use the new UUID from `blkid`.

---

# 5. Storage: ZFS and NFS

## 5.1 ZFS pool and datasets

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
ls -l /dev/disk/by-id/ | grep T-FORCE        # confirm both SSDs before creating the pool
sudo zpool create -o ashift=12 -o autotrim=on -O compression=zstd -O atime=off -O xattr=sa \
  datapool \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000A \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000B
for d in k8s datasets backups claude monitoring; do sudo zfs create datapool/$d; done
sudo chown athman:athman /datapool/claude
else echo "STOP: wrong node, run this on storage-01"; fi
```

`zpool create` erases both SSDs. The pool is a **stripe** (no redundancy) until two identical SSDs are attached as mirrors:

```bash
sudo zpool attach datapool /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000A /dev/disk/by-id/ata-NEW-DISK-1-ID
sudo zpool attach datapool /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000B /dev/disk/by-id/ata-NEW-DISK-2-ID
```

(Replace the two `NEW-DISK` names with the real ids from `ls -l /dev/disk/by-id/` when the disks arrive.)

**Check:** `zpool status datapool` → `ONLINE`, no errors; `zfs list` shows the five datasets.

## 5.2 NFS exports

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo tee /etc/exports >/dev/null <<'EOF'
/datapool/k8s 192.168.50.0/24(rw,sync,no_subtree_check,no_root_squash) 10.10.10.0/24(rw,sync,no_subtree_check,no_root_squash)
/datapool/claude 192.168.50.0/24(rw,sync,no_subtree_check,root_squash)
EOF
sudo exportfs -ra && sudo exportfs -v
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 5.3 Claude share on ubnvme

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
mkdir -p ~/claude
grep -q datapool/claude /etc/fstab || echo '192.168.50.12:/datapool/claude  /home/athman/claude  nfs  nfsvers=4.2,_netdev,nofail,x-systemd.automount  0 0' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload && ls ~/claude && touch ~/claude/.write-test && rm ~/claude/.write-test && echo "claude share OK"
else echo "STOP: wrong node, run this on ubnvme"; fi
```

## 5.4 Second copy of eagle's backups (any time)

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
rsync -aH --info=progress2 /data/backups /data/Lexar_backup athman@storage-01:/datapool/backups/
else echo "STOP: wrong node, run this on eagle"; fi
```

(Needs write access for `athman` on `/datapool/backups`: on storage-01 run `sudo chown athman:athman /datapool/backups` once.)

---

# 6. Kubernetes Cluster

Kubernetes v1.37 with kubeadm, containerd, Flannel on `mgmt0`. storage-01 is the control plane and also runs pods; eagle is the GPU worker.

## 6.1 Prerequisites (both nodes)

The two blocks are identical except the `--node-ip` line.

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo swapoff -a && sudo sed -i '/\sswap\s/ s/^/#/' /etc/fstab
printf 'overlay\nbr_netfilter\n' | sudo tee /etc/modules-load.d/k8s.conf
sudo modprobe overlay && sudo modprobe br_netfilter
printf 'net.bridge.bridge-nf-call-iptables=1\nnet.bridge.bridge-nf-call-ip6tables=1\nnet.ipv4.ip_forward=1\n' | sudo tee /etc/sysctl.d/99-k8s.conf
sudo sysctl --system
sudo apt install -y containerd
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd
sudo mkdir -p /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt update && sudo apt install -y -o Dpkg::Options::="--force-confold" kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
echo 'KUBELET_EXTRA_ARGS=--node-ip=192.168.50.12' | sudo tee /etc/default/kubelet
else echo "STOP: wrong node, run this on storage-01"; fi
```

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo swapoff -a && sudo sed -i '/\sswap\s/ s/^/#/' /etc/fstab
printf 'overlay\nbr_netfilter\n' | sudo tee /etc/modules-load.d/k8s.conf
sudo modprobe overlay && sudo modprobe br_netfilter
printf 'net.bridge.bridge-nf-call-iptables=1\nnet.bridge.bridge-nf-call-ip6tables=1\nnet.ipv4.ip_forward=1\n' | sudo tee /etc/sysctl.d/99-k8s.conf
sudo sysctl --system
sudo apt install -y containerd
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd
sudo mkdir -p /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt update && sudo apt install -y -o Dpkg::Options::="--force-confold" kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
echo 'KUBELET_EXTRA_ARGS=--node-ip=192.168.50.11' | sudo tee /etc/default/kubelet
else echo "STOP: wrong node, run this on eagle"; fi
```

`--force-confold` keeps `/etc/default/kubelet`. If a package prompt ever asks about that file, answer **N** (keep the current version).

**Check (each node):** `cat /etc/default/kubelet` shows its own IP (`.12` on storage-01, `.11` on eagle).

## 6.2 Control plane

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo kubeadm init --apiserver-advertise-address=192.168.50.12 --pod-network-cidr=10.244.0.0/16
mkdir -p ~/.kube && sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown athman:athman ~/.kube/config
kubectl taint nodes storage-01 node-role.kubernetes.io/control-plane-

# Flannel, forced onto the management interface
curl -sLO https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
sed -i 's/- --kube-subnet-mgr/- --kube-subnet-mgr\n        - --iface=mgmt0/' kube-flannel.yml
grep -n -- '--iface=mgmt0' kube-flannel.yml           # must print one line
kubectl apply -f kube-flannel.yml

# NodePorts only on the management network
kubectl -n kube-system get cm kube-proxy -o yaml \
  | sed 's/nodePortAddresses: null/nodePortAddresses: ["192.168.50.0\/24"]/' | kubectl apply -f -
kubectl -n kube-system rollout restart ds kube-proxy

kubeadm token create --print-join-command > ~/join-command.txt && chmod 600 ~/join-command.txt
else echo "STOP: wrong node, run this on storage-01"; fi
```

The join line contains a secret token: it is written to a file, not printed. Copy it to eagle with `scp` and delete it after the join.

## 6.3 Join eagle

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
scp athman@storage-01:join-command.txt /tmp/join-command.txt
sudo bash /tmp/join-command.txt && rm -f /tmp/join-command.txt
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
rm -f ~/join-command.txt
kubectl label node eagle node-role.kubernetes.io/worker= gpu=rtx3060
kubectl get nodes -o wide
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check:**

- `kubectl get nodes -o wide`: both `Ready`, INTERNAL-IP `192.168.50.12` and `192.168.50.11`.
- `kubectl get pods -A | grep -v Running`: only the header line.
- DNS test: `kubectl run dnstest --rm -it --image=busybox:1.36 --restart=Never -- nslookup kubernetes.default.svc.cluster.local` returns `10.96.0.1`. Use the full name: busybox `nslookup` ignores search domains.

## 6.4 kubectl on ubnvme (optional)

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
sudo snap install kubectl --classic
mkdir -p ~/.kube && scp athman@storage-01:.kube/config ~/.kube/config && chmod 600 ~/.kube/config
kubectl get nodes
else echo "STOP: wrong node, run this on ubnvme"; fi
```

---

# 7. GPU in Kubernetes

## 7.1 NVIDIA Container Toolkit

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
sudo apt update && sudo apt install -y nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=containerd --set-as-default
sudo systemctl restart containerd
nvidia-ctk --version
else echo "STOP: wrong node, run this on eagle"; fi
```

**Check:** a drop-in exists in `/etc/containerd/conf.d/` (as built: `99-nvidia.toml`) and `systemctl status nvidia-cdi-refresh` is present (regenerates the GPU description after driver updates).

## 7.2 NVIDIA device plugin

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl apply -f https://raw.githubusercontent.com/NVIDIA/k8s-device-plugin/v0.20.2/deployments/static/nvidia-device-plugin.yml
kubectl -n kube-system patch ds nvidia-device-plugin-daemonset --type merge \
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"gpu":"rtx3060"}}}}}'
sleep 30
kubectl -n kube-system get pods -l name=nvidia-device-plugin-ds -o wide
kubectl get node eagle -o jsonpath='{.status.capacity.nvidia\.com/gpu}{"\n"}'
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** one device-plugin pod, on eagle; capacity `1`. Without the `nodeSelector` the plugin crash-loops on storage-01 (no GPU).

## 7.3 GPU test pod

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl run gpu-test --rm -it --restart=Never --image=nvcr.io/nvidia/cuda:13.0.0-base-ubuntu24.04 \
  --overrides='{"spec":{"nodeSelector":{"gpu":"rtx3060"},"containers":[{"name":"gpu-test","image":"nvcr.io/nvidia/cuda:13.0.0-base-ubuntu24.04","command":["nvidia-smi"],"resources":{"limits":{"nvidia.com/gpu":1}}}]}}'
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `nvidia-smi` output showing the RTX 3060. Any CUDA base image whose CUDA version is not newer than the driver's works.

Ollama runs on eagle **outside** Kubernetes and uses VRAM the scheduler cannot see: unload models (`ollama stop MODEL`) before large GPU pods.

---

# 8. Helm, NFS CSI Driver and Default StorageClass

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
helm version

helm repo add csi-driver-nfs https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts
helm repo update
helm install csi-driver-nfs csi-driver-nfs/csi-driver-nfs -n kube-system

cat > ~/sc-nfs.yaml <<'EOF'
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: nfs
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: nfs.csi.k8s.io
parameters:
  server: 192.168.50.12
  share: /datapool/k8s
mountOptions:
  - nfsvers=4.2
reclaimPolicy: Delete
volumeBindingMode: Immediate
EOF
kubectl apply -f ~/sc-nfs.yaml
kubectl get sc
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check:** create a 1 Gi ReadWriteMany claim, write a file from a pod on eagle, see it under `/datapool/k8s/` on storage-01, delete the claim and see its folder disappear. Folders outside `/datapool/k8s` are never touched.

```bash
if [ "$(hostname)" = "storage-01" ]; then
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: test-nfs}
spec:
  accessModes: [ReadWriteMany]
  resources: {requests: {storage: 1Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: test-nfs}
spec:
  nodeSelector: {gpu: rtx3060}
  containers:
  - name: c
    image: busybox:1.36
    command: ["sh","-c","echo hello-from-eagle > /data/hello.txt && sleep 3600"]
    volumeMounts: [{name: v, mountPath: /data}]
  volumes: [{name: v, persistentVolumeClaim: {claimName: test-nfs}}]
EOF
sleep 20 && find /datapool/k8s -name hello.txt -exec cat {} \;
kubectl delete pod test-nfs && kubectl delete pvc test-nfs
else echo "STOP: wrong node, run this on storage-01"; fi
```

---

# 9. Headlamp (Kubernetes Web UI)

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo update
helm install headlamp headlamp/headlamp -n kube-system --set service.type=NodePort --set service.nodePort=32554
kubectl -n kube-system get svc headlamp
kubectl get clusterrolebinding | grep headlamp            # chart binds its account to cluster-admin
kubectl -n kube-system create token headlamp --duration=720h > ~/headlamp-token.txt && chmod 600 ~/headlamp-token.txt
else echo "STOP: wrong node, run this on storage-01"; fi
```

Open `http://192.168.50.12:32554` and log in with the token: `cat ~/headlamp-token.txt` on storage-01, copy and paste it straight into the login box. Never paste it into a chat or a note. Renew every 30 days with the same `create token` line. If a token leaks: `kubectl -n kube-system delete sa headlamp` then `helm upgrade headlamp headlamp/headlamp -n kube-system --reuse-values` (cancels every token of that account).

---

# 10. Monitoring (kube-prometheus-stack)

All monitoring pods run on storage-01 (always on), with data on local ZFS volumes. Hosts keep their own node exporters, scraped as extra jobs.

## 10.1 Host node exporters

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
echo 'ARGS="--web.listen-address=192.168.50.12:9100"' | sudo tee /etc/default/prometheus-node-exporter
# Wait for the network and retry: at boot mgmt0 may not have its address yet
sudo mkdir -p /etc/systemd/system/prometheus-node-exporter.service.d
printf '[Unit]\nWants=network-online.target\nAfter=network-online.target\n\n[Service]\nRestart=on-failure\nRestartSec=5\n' \
  | sudo tee /etc/systemd/system/prometheus-node-exporter.service.d/override.conf
sudo systemctl daemon-reload && sudo systemctl restart prometheus-node-exporter
sleep 5; curl -s http://192.168.50.12:9100/metrics | grep -c '^node_zfs'     # more than 0
else echo "STOP: wrong node, run this on storage-01"; fi
```

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
echo 'ARGS="--web.listen-address=192.168.50.11:9100"' | sudo tee /etc/default/prometheus-node-exporter
sudo systemctl restart prometheus-node-exporter
sleep 5; curl -s http://192.168.50.11:9100/metrics | grep -c '^node_cpu'
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ ubnvme

ubnvme runs node exporter in Docker (`~/monitoring-stack/docker-compose.yml`, service `node-exporter`, port 9100). On a fresh laptop, this is the only service needed:

```bash
if [ "$(hostname)" = "ubnvme" ]; then
mkdir -p ~/monitoring-stack && cd ~/monitoring-stack
cat > docker-compose.yml <<'EOF'
services:
  node-exporter:
    image: prom/node-exporter:latest
    container_name: node-exporter
    restart: unless-stopped
    pid: host
    network_mode: host
    command: ["--path.rootfs=/host", "--web.listen-address=192.168.50.20:9100"]
    volumes: ["/:/host:ro,rslave"]
EOF
docker compose up -d && docker compose ps
else echo "STOP: wrong node, run this on ubnvme"; fi
```

(The as-built laptop file still lists the old `prometheus` and `grafana` services; their containers were removed. Do not run `docker compose up -d` there until those services are deleted from the file.)

## 10.2 Local volumes on the ZFS pool

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo mkdir -p /datapool/monitoring/{prometheus,alertmanager,grafana}
sudo chown 1000:2000 /datapool/monitoring/prometheus /datapool/monitoring/alertmanager
sudo chown 472:472  /datapool/monitoring/grafana

cat > ~/monitoring-pv.yaml <<'EOF'
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: local-zfs
provisioner: kubernetes.io/no-provisioner
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Retain
---
apiVersion: v1
kind: PersistentVolume
metadata: {name: monitoring-prometheus}
spec:
  capacity: {storage: 50Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-zfs
  local: {path: /datapool/monitoring/prometheus}
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - {key: kubernetes.io/hostname, operator: In, values: [storage-01]}
---
apiVersion: v1
kind: PersistentVolume
metadata: {name: monitoring-alertmanager}
spec:
  capacity: {storage: 2Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-zfs
  local: {path: /datapool/monitoring/alertmanager}
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - {key: kubernetes.io/hostname, operator: In, values: [storage-01]}
---
apiVersion: v1
kind: PersistentVolume
metadata: {name: monitoring-grafana}
spec:
  capacity: {storage: 5Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-zfs
  local: {path: /datapool/monitoring/grafana}
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - {key: kubernetes.io/hostname, operator: In, values: [storage-01]}
EOF
kubectl apply -f ~/monitoring-pv.yaml
kubectl get sc local-zfs && kubectl get pv | grep monitoring        # 3 PVs, Available
else echo "STOP: wrong node, run this on storage-01"; fi
```

The three PV sizes are different on purpose: each claim (50, 2, 5 Gi) can only bind to its own volume.

## 10.3 Namespace and Grafana admin secret

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl create namespace monitoring
read -s -p "New Grafana admin password: " GPW; echo
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin --from-literal=admin-password="$GPW"
unset GPW
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 10.4 Values file

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
cat > ~/kps-values.yaml <<'EOF'
# kube-prometheus-stack - home lab (storage-01 runs everything)
nodeExporter:
  enabled: false            # hosts run their own node exporters
kubeControllerManager:
  enabled: false            # kubeadm binds these to localhost
kubeScheduler:
  enabled: false
kubeEtcd:
  enabled: false
kubeProxy:
  enabled: false

prometheusOperator:
  nodeSelector: {kubernetes.io/hostname: storage-01}
  admissionWebhooks:
    patch:
      nodeSelector: {kubernetes.io/hostname: storage-01}

kube-state-metrics:
  nodeSelector: {kubernetes.io/hostname: storage-01}

prometheus:
  service:
    type: NodePort
    nodePort: 30090
  prometheusSpec:
    nodeSelector: {kubernetes.io/hostname: storage-01}
    retention: 90d
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false
    ruleSelectorNilUsesHelmValues: false
    probeSelectorNilUsesHelmValues: false
    storageSpec:
      volumeClaimTemplate:
        spec:
          storageClassName: local-zfs
          accessModes: [ReadWriteOnce]
          resources: {requests: {storage: 50Gi}}
    additionalScrapeConfigs:
      - job_name: node_exporter
        static_configs:
          - targets: ['192.168.50.11:9100', '192.168.50.12:9100', '192.168.50.20:9100']
      - job_name: nvidia_gpu
        static_configs:
          - targets: ['192.168.50.11:9835']
            labels: {nodename: eagle}

alertmanager:
  service:
    type: NodePort
    nodePort: 30903
  alertmanagerSpec:
    nodeSelector: {kubernetes.io/hostname: storage-01}
    storage:
      volumeClaimTemplate:
        spec:
          storageClassName: local-zfs
          accessModes: [ReadWriteOnce]
          resources: {requests: {storage: 2Gi}}

grafana:
  nodeSelector: {kubernetes.io/hostname: storage-01}
  service:
    type: NodePort
    nodePort: 30300
  admin:
    existingSecret: grafana-admin
    userKey: admin-user
    passwordKey: admin-password
  persistence:
    enabled: true
    storageClassName: local-zfs
    size: 5Gi
EOF
else echo "STOP: wrong node, run this on storage-01"; fi
```

The `*SelectorNilUsesHelmValues: false` lines make Prometheus pick up **every** ServiceMonitor, PodMonitor and rule in the cluster, not only those labelled by this release. DCGM (Phase 11) relies on it. The `nvidia_gpu` job is the older custom exporter on eagle; leave it out if that exporter is not installed.

## 10.5 Install and verify

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm install kps prometheus-community/kube-prometheus-stack -n monitoring -f ~/kps-values.yaml
else echo "STOP: wrong node, run this on storage-01"; fi
```

Wait 2–3 minutes (images download; readiness probes fail for the first seconds, which is normal), then:

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl -n monitoring get pods -o wide           # all on storage-01: prometheus 2/2, alertmanager 2/2, grafana 3/3, operator 1/1, ksm 1/1
kubectl -n monitoring get pvc                    # 3 claims Bound to monitoring-* volumes
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login     # grafana 200
curl -s http://192.168.50.12:30090/api/v1/targets | grep -o '"health":"[a-z]*"' | sort | uniq -c
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** about 20 targets `"up"` (ubnvme's node exporter is down when the laptop is away: expected). To list any target that is down, with its error:

```bash
curl -s http://192.168.50.12:30090/api/v1/targets | python3 -c '
import json,sys
for t in json.load(sys.stdin)["data"]["activeTargets"]:
    if t["health"]!="up": print(t["scrapePool"], t["scrapeUrl"], t["lastError"])'
```

The Grafana pod log may show `OSError: [Errno 98] Address in use` from a sidecar: harmless (two sidecars share one health port).

**Querying Prometheus with curl:** always use `-G --data-urlencode`, because curl treats `{ }` in a URL as a pattern:

```bash
curl -s -G http://192.168.50.12:30090/api/v1/query --data-urlencode 'query=up{job="node_exporter"}' ; echo
```

## 10.6 Grafana dashboards

Log in at `http://192.168.50.12:30300` as `admin` with the password from 10.3.

1. **Kubernetes dashboards** are already installed by the chart (folder *General*, titles *Kubernetes / Compute Resources / …*).
2. **Node Exporter Full:** *Dashboards → New → Import*, ID **1860**, *Load*, *Import*. In the dashboard choose Datasource `Prometheus`, Job `node_exporter`, Host `192.168.50.12:9100` (storage-01), `.11` (eagle) or `.20` (ubnvme).
3. **Eagle - RTX 3060 GPU Telemetry:** import `eagle-rtx3060-gpu.json` (custom exporter, data source UID `prometheus`).
4. **DCGM dashboard:** import `dcgm-gpu-eagle.json` after Phase 11.

If an imported dashboard shows red triangles and "No data", its panels point to another Grafana's data source: *Edit → Settings → JSON Model*, replace the old data source UID with `prometheus` (the UID of the chart's data source; confirm under *Connections → Data sources → Prometheus*, end of the URL), *Save*.

---

# 11. DCGM Exporter (NVIDIA GPU metrics)

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
helm repo add gpu-helm-charts https://nvidia.github.io/dcgm-exporter/helm-charts
helm repo update
cat > ~/dcgm-values.yaml <<'EOF'
nodeSelector:
  gpu: rtx3060
serviceMonitor:
  enabled: true
  interval: 30s        # must be >= the chart's scrapeTimeout (25s)
EOF
helm install dcgm-exporter gpu-helm-charts/dcgm-exporter -n monitoring -f ~/dcgm-values.yaml
else echo "STOP: wrong node, run this on storage-01"; fi
```

No RuntimeClass is needed: the NVIDIA runtime is containerd's default on eagle (Phase 7.1).

**Wait about 2 minutes** (the readiness probe starts after ~45 s), then:

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl -n monitoring get pods -l app.kubernetes.io/name=dcgm-exporter -o wide        # 1/1 Running on eagle
kubectl -n monitoring get servicemonitor dcgm-exporter -o jsonpath='{.spec.endpoints[0].interval} {.spec.endpoints[0].scrapeTimeout}{"\n"}'   # 30s 25s
curl -s http://192.168.50.12:30090/api/v1/scrape_pools | tr ',' '\n' | grep -i dcgm     # serviceMonitor/monitoring/dcgm-exporter/0
curl -s -G http://192.168.50.12:30090/api/v1/query --data-urlencode 'query=DCGM_FI_DEV_GPU_TEMP_CELSIUS' ; echo
curl -s -G http://192.168.50.12:30090/api/v1/query --data-urlencode 'query=count by (__name__) ({__name__=~"DCGM_.*"})' | grep -o '"__name__":"[^"]*"'
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** the temperature query returns a value with labels `gpu="0"`, `modelName="NVIDIA GeForce RTX 3060"`, `hostname="eagle"`; the last command lists 15 metric names.

**Normal log lines on a GeForce card:** `Profiling is not supported for this group of GPUs` and `Skipping configured metric … DCGM_FI_PROF_*`. Profiling metrics exist only on data-center GPUs.

**Known traps**

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| Pod Running, no `dcgm` scrape pool, no data | ServiceMonitor interval shorter than its scrape timeout (e.g. 15 s vs 25 s); the operator silently skips it | Interval 30 s, `helm upgrade dcgm-exporter gpu-helm-charts/dcgm-exporter -n monitoring -f ~/dcgm-values.yaml` |
| Query `DCGM_FI_DEV_GPU_TEMP` is empty | 4.x names carry units | `DCGM_FI_DEV_GPU_TEMP_CELSIUS`, `…_RATIO`, `…_BYTES`, `…_WATTS` |
| Two values per panel during a GPU job | DCGM adds `exported_pod` / `exported_namespace` labels while a pod holds the GPU | Wrap queries in `max by (gpu) (…)` (done in `dcgm-gpu-eagle.json`) |
| Public dashboard 12239 shows no data | Written for the old metric names | Use `dcgm-gpu-eagle.json` |

**Dashboard and load test:** import `dcgm-gpu-eagle.json` (UID `dcgm-eagle`), then run a GPU job and watch utilisation, power, temperature and the *Pods using the GPU* table:

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl run gpu-burn --rm -it --restart=Never --image=nvcr.io/nvidia/k8s/cuda-sample:nbody \
  --overrides='{"spec":{"nodeSelector":{"gpu":"rtx3060"},"containers":[{"name":"gpu-burn","image":"nvcr.io/nvidia/k8s/cuda-sample:nbody","args":["-benchmark","-numbodies=2000000"],"resources":{"limits":{"nvidia.com/gpu":1}}}]}}'
else echo "STOP: wrong node, run this on storage-01"; fi
```

As built: GPU 100 %, ~72 °C peak, ~170 W, PCIe replays 0. (`gpu-burn` is only the pod's name; it is not a program to install.)

---

# 12. Tailscale Remote Access

## 12.1 Install and join (all three machines)

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01 (also the subnet router)

```bash
if [ "$(hostname)" = "storage-01" ]; then
curl -fsSL https://tailscale.com/install.sh | sh
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee /etc/sysctl.d/99-tailscale.conf && sudo sysctl --system
sudo tailscale up --advertise-routes=192.168.50.0/24
else echo "STOP: wrong node, run this on storage-01"; fi
```

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --accept-routes
else echo "STOP: wrong node, run this on ubnvme"; fi
```

Each `tailscale up` prints a login URL: open it and sign in with the same account.

## 12.2 Admin console

At `login.tailscale.com/admin/machines`:

1. storage-01 → *Edit route settings* → approve **192.168.50.0/24**.
2. eagle and storage-01 → *Disable key expiry*.
3. *DNS* → MagicDNS on.

As built, the subnet route is advertised from the lab (record the advertising node with `tailscale status` if it was set up on a different machine).

**Check (from ubnvme on a phone hotspot, not the home Wi-Fi):**

```bash
if [ "$(hostname)" = "ubnvme" ]; then
tailscale status
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login     # 200 through the tailnet
ssh athman@storage-01 hostname
else echo "STOP: wrong node, run this on ubnvme"; fi
```

As-built tailnet addresses: eagle `100.64.0.11`, storage-01 `100.64.0.12`, ubnvme `100.64.0.20`.

---

# 13. Claude Code on ubnvme

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
curl -fsSL https://claude.ai/install.sh | bash
claude --version
cp ~/claude/Home_Lab_AI_InfiniBand_Cluster.md ~/claude/CLAUDE.md 2>/dev/null || echo "copy the latest lab document to ~/claude/CLAUDE.md"
cd ~/claude && claude
else echo "STOP: wrong node, run this on ubnvme"; fi
```

Sign in with the Claude subscription at the first start. Keep "ask before commands and edits" on. If `claude` exits right after an automatic update, start it again; `claude doctor` checks the installation. Replace `~/claude/CLAUDE.md` after each revision of the Architecture document.

---

# 14. Ollama Network Settings and Open WebUI on Kubernetes

Ollama keeps running on eagle (outside Kubernetes, next to the GPU). Open WebUI runs as a pod on storage-01 with its data on the ZFS pool, reachable from the management network and the tailnet.

## 14.1 Ollama: listen on the management network, protect the VRAM

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
sudo mkdir -p /etc/systemd/system/ollama.service.d
sudo tee /etc/systemd/system/ollama.service.d/override.conf >/dev/null <<'EOF'
[Service]
Environment="OLLAMA_HOST=192.168.50.11:11434"
Environment="OLLAMA_MAX_LOADED_MODELS=1"
Environment="OLLAMA_CONTEXT_LENGTH=8192"
Environment="OLLAMA_GPU_OVERHEAD=536870912"
EOF
sudo systemctl daemon-reload && sudo systemctl restart ollama
sleep 3; ss -ltn | grep 11434                       # 192.168.50.11:11434, never 0.0.0.0 or Wi-Fi

grep -q 'OLLAMA_HOST=192.168.50.11' ~/.bashrc || echo 'export OLLAMA_HOST=192.168.50.11:11434' >> ~/.bashrc
export OLLAMA_HOST=192.168.50.11:11434
ollama list
else echo "STOP: wrong node, run this on eagle"; fi
```

The `ollama` command now needs `OLLAMA_HOST`; without it the CLI tries `localhost` and reports that it cannot connect.

### ▶ storage-01 (check from the cluster side)

```bash
if [ "$(hostname)" = "storage-01" ]; then
curl -s -m 5 http://192.168.50.11:11434/api/tags | head -c 200 ; echo      # {"models":[...
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 14.2 Storage, namespace and secret

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
sudo zfs create datapool/openwebui
cat > ~/openwebui-pv.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolume
metadata: {name: apps-openwebui}
spec:
  capacity: {storage: 10Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-zfs
  local: {path: /datapool/openwebui}
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - {key: kubernetes.io/hostname, operator: In, values: [storage-01]}
EOF
kubectl apply -f ~/openwebui-pv.yaml
kubectl create namespace apps
kubectl -n apps create secret generic openwebui-secret \
  --from-literal=WEBUI_SECRET_KEY="$(openssl rand -hex 32)"
else echo "STOP: wrong node, run this on storage-01"; fi
```

The `local-zfs` StorageClass was created in Phase 10.2. The session key is random and never shown; it keeps users logged in across pod restarts.

## 14.3 Deploy

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
cat > ~/openwebui.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: openwebui-data, namespace: apps}
spec:
  storageClassName: local-zfs
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 10Gi}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: openwebui, namespace: apps}
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app: openwebui}}
  template:
    metadata: {labels: {app: openwebui}}
    spec:
      nodeSelector: {kubernetes.io/hostname: storage-01}
      containers:
      - name: openwebui
        image: ghcr.io/open-webui/open-webui:main
        ports: [{containerPort: 8080}]
        env:
        - {name: OLLAMA_BASE_URL, value: "http://192.168.50.11:11434"}
        - name: WEBUI_SECRET_KEY
          valueFrom: {secretKeyRef: {name: openwebui-secret, key: WEBUI_SECRET_KEY}}
        volumeMounts: [{name: data, mountPath: /app/backend/data}]
        resources:
          requests: {cpu: 250m, memory: 1Gi}
          limits: {memory: 4Gi}
        readinessProbe:
          httpGet: {path: /health, port: 8080}
          initialDelaySeconds: 30
          periodSeconds: 10
      volumes:
      - name: data
        persistentVolumeClaim: {claimName: openwebui-data}
---
apiVersion: v1
kind: Service
metadata: {name: openwebui, namespace: apps}
spec:
  type: NodePort
  selector: {app: openwebui}
  ports: [{port: 8080, targetPort: 8080, nodePort: 30080}]
EOF
kubectl apply -f ~/openwebui.yaml
kubectl -n apps get pods -w          # wait for 1/1 Running (large image), then Ctrl+C
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Check:**

```bash
if [ "$(hostname)" = "storage-01" ]; then
kubectl -n apps get pvc openwebui-data                                                   # Bound
curl -s -o /dev/null -w 'openwebui %{http_code}\n' http://192.168.50.12:30080/health     # openwebui 200
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 14.4 First login and settings

1. **Immediately** open `http://192.168.50.12:30080` and sign up: the first account becomes the admin.
2. *Admin Panel → Settings → General*: turn off **Enable New Sign Ups**.
3. *Admin Panel → Settings → Connections*: Ollama `http://192.168.50.11:11434` shows a green check.
4. *Admin Panel → Settings → Documents*: Embedding Model Engine **Ollama**, model **`bge-m3:latest`** (indexing runs on eagle's GPU).
5. New chat: the model selector lists the Ollama models. Test a small one first (`gemma4`, `deepseek-r1`).

*Workspace → Models* shows only custom presets ("No models yet" is normal); use it for per-model settings, e.g. Context Length 4096 for the 24 GB models.

## 14.5 Retire the laptop copy (after a day or two)

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
C=$(docker ps -a --format '{{.Names}}' | grep -i webui | head -1); echo "removing: $C"
docker stop "$C" && docker rm "$C"          # its volume stays until removed with docker volume rm
else echo "STOP: wrong node, run this on ubnvme"; fi
```

To keep the old chats, copy the data first: stop the container, `docker run --rm --volumes-from "$C" -v ~/:/backup alpine tar czf /backup/openwebui-data.tgz -C /app/backend/data .`, copy the archive to storage-01, scale the deployment to 0, unpack it into `/datapool/openwebui`, scale back to 1. The new image upgrades the database; the old version cannot read it afterwards.

---

# 15. Final Acceptance Checks

## 15.1 Per node

### ▶ eagle

```bash
if [ "$(hostname)" = "eagle" ]; then
ip -br addr | grep -E 'mgmt0|rail1|ibp'          # 192.168.50.11, 10.10.20.1, 10.10.10.1
ip route | grep default                            # only via wlp7s0
cat /sys/bus/pci/devices/0000:05:00.0/mlx4_port{1,2}     # ib / eth
nvidia-smi --query-gpu=name,driver_version,temperature.gpu --format=csv
ss -ltn | grep 11434                               # Ollama on 192.168.50.11:11434 only
df -h /data
tailscale status | head -3
else echo "STOP: wrong node, run this on eagle"; fi
```

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
ip -br addr | grep -E 'mgmt0|rail1|ibp'          # 192.168.50.12, 10.10.20.2, 10.10.10.2
ip route | grep default                            # only via wlp6s0
cat /sys/bus/pci/devices/0000:04:00.0/mlx4_port{1,2}     # ib / eth
systemctl is-active opensm@0x0002c90300000002      # active
zpool status -x                                    # all pools are healthy
sudo exportfs -v | grep datapool
kubectl get nodes                                  # both Ready
kubectl get pods -A | grep -v Running              # header line only
kubectl -n monitoring get pods
kubectl -n apps get pods                           # openwebui and n8n 1/1 Running
cd ~/ansible && ansible-playbook playbooks/health.yml 2>&1 | grep -E 'FAIL|All checks'   # All checks passed (after Phase 17)
curl -s http://192.168.50.12:30090/api/v1/targets | grep -o '"health":"[a-z]*"' | sort | uniq -c
else echo "STOP: wrong node, run this on storage-01"; fi
```

### ▶ ubnvme

```bash
if [ "$(hostname)" = "ubnvme" ]; then
mount | grep datapool/claude
docker compose -f ~/monitoring-stack/docker-compose.yml ps    # node-exporter Up
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login
curl -s -o /dev/null -w 'headlamp %{http_code}\n' http://192.168.50.12:32554/
else echo "STOP: wrong node, run this on ubnvme"; fi
```

## 15.2 Service map

| Service | URL | Login |
| :--- | :--- | :--- |
| Grafana | `http://192.168.50.12:30300` | `admin` + password from secret `monitoring/grafana-admin` |
| Prometheus | `http://192.168.50.12:30090` | none (management network / tailnet only) |
| Alertmanager | `http://192.168.50.12:30903` | none |
| Headlamp | `http://192.168.50.12:32554` | token in `~/headlamp-token.txt` (storage-01) |
| Kubernetes API | `https://192.168.50.12:6443` | `~/.kube/config` |
| Open WebUI | `http://192.168.50.12:30080` | own account (first account = admin) |
| Ollama API | `http://192.168.50.11:11434` | none (management network only) |
| n8n | `http://192.168.50.12:30678` | owner account (created on first visit) |
| Slack `#lab-alerts` | private workspace | apps `Alertmanager` (webhook) and `Lab Assistant` (bot) |

## 15.3 Still to do after the build

Firewall (`ufw`) on all machines and key-only SSH on eagle; BIOS *Restore on AC power loss → On*; unattended security updates without reboot; ZFS mirrors when the new SSDs arrive. See *Open Items* in the Architecture document.

---

# 16. InfiniBand and RoCE Bring-up

Cabling: HCA **port 1 ↔ port 1** (rail 0, InfiniBand), **port 2 ↔ port 2** (rail 1, Ethernet). A crossed cable (port 1 ↔ port 2) cannot link: one end speaks InfiniBand, the other Ethernet. All blocks run on storage-01; eagle is reached with the Ansible key (Phase 17) or any SSH key.

## 16.1 Links, addresses, OpenSM

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  ibstat | grep -E "Port [12]:|State:|Physical state:|Rate:|Link layer:"
  ip -br addr show ibp4s0; ip -br addr show rail1
  echo "OpenSM: $(systemctl is-active opensm@0x0002c90300000002)"
  ssh athman@192.168.50.11 'ibstat | grep -E "Port [12]:|State:|Physical state:|Rate:|Link layer:"; ip -br addr show ibp5s0; ip -br addr show rail1'
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** on both nodes port 1 `Active`, `LinkUp`, `Rate: 40`, `InfiniBand`; port 2 `Active`, `LinkUp`, `Rate: 10`, `Ethernet`; `ibp4s0`/`ibp5s0` UP with MTU 65520 (IPoIB connected mode); OpenSM `active`. `Initializing` on port 1 means OpenSM has not swept yet; `Polling` means no cable partner.

## 16.2 Traffic on both rails

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  ping -c 3 -W 2 10.10.10.1                      # rail 0 (IPoIB); first packet slower (path query to OpenSM)
  ping -c 3 -W 2 -M do -s 8972 10.10.20.1        # rail 1, full 9000-byte frames, no fragmentation
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** 0 % loss on both; about 0.12 ms on rail 0 and 0.2 ms on rail 1.

## 16.3 RDMA baselines (perftest)

On Ubuntu 26.04 the RDMA device is named after the interface: `ibp4s0` on storage-01, `ibp5s0` on eagle. The server side runs on eagle in the background; the client runs on storage-01.

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  for t in "ib_write_bw -i 1 --report_gbits" "ib_write_lat -i 1" "ib_write_bw -i 2 -R --report_gbits" "ib_write_lat -i 2 -R"; do
    set -- $t; tool=$1; shift
    case "$*" in *"-i 2"*) peer=10.10.20.1 ;; *) peer=10.10.10.1 ;; esac
    echo "===== $tool $* ====="
    ssh athman@192.168.50.11 "timeout 60 $tool -d ibp5s0 -F $*" > /tmp/srv.txt 2>&1 &
    sleep 3
    $tool -d ibp4s0 -F "$@" $peer | grep -E "Link type|GID index|^ *[0-9]+ +[0-9]+"
    wait
  done
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected (as built, PCIe 3.0 x1 slots):** InfiniBand 6.49 Gb/s and 1.52 µs average; RoCE v1 6.49 Gb/s and 1.70 µs average (`Link type : Ethernet`, `GID index : 1`). On a slot of x4 or wider, QDR gives about 25–31 Gb/s.

## 16.4 PCIe width and RoCE GIDs

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  d=/sys/bus/pci/devices/0000:04:00.0; echo "storage-01 now: $(cat $d/current_link_speed) x$(cat $d/current_link_width)  max: x$(cat $d/max_link_width)"
  ssh athman@192.168.50.11 'd=/sys/bus/pci/devices/0000:05:00.0; echo "eagle now: $(cat $d/current_link_speed) x$(cat $d/current_link_width)  max: x$(cat $d/max_link_width)"'
  p=/sys/class/infiniband/ibp4s0/ports/2
  for i in 0 1; do echo "GID $i  $(cat $p/gid_attrs/types/$i)  $(cat $p/gids/$i)"; done
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `8.0 GT/s PCIe x1  max: x8` on both nodes (the B650 Eagle AX secondary slots are x1); GID 0 = `fe80::…` (from the MAC), GID 1 = `::ffff:0a0a:1402` (`10.10.20.2`), both `IB/RoCE v1`.

Full GID table on either node: [`fabric/show_gids`](../fabric/show_gids) (`install -m 755 fabric/show_gids ~/.local/bin/`). Expected: one row on port 1 (InfiniBand, empty NETDEV) and two rows on port 2 (`rail1`), on both nodes. Inbox `rdma-core` has no `show_gids`; it ships only with NVIDIA/Mellanox OFED.

Next (separate procedures): NFS over RDMA and the `nfs-rdma` StorageClass; Soft-RoCE v2; RDMA for pods.

---

# 17. Ansible: Baseline and Health Checks

storage-01 is the control node; eagle is managed over SSH with a dedicated key. The project is published (sanitized) in the GitHub showcase under `automation/ansible/`.

## 17.1 Install, key, project

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  sudo apt update && sudo apt install -y ansible
  [ -f ~/.ssh/id_ed25519_ansible ] || ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_ansible -C "ansible@storage-01" -N ""
  ssh-copy-id -i ~/.ssh/id_ed25519_ansible.pub athman@192.168.50.11
  ssh -i ~/.ssh/id_ed25519_ansible athman@192.168.50.11 hostname          # eagle, no password
  cd ~/showcase/ai-infiniband-homelab && git pull
  cp -rn automation/ansible ~/ansible
  sed -i 's/^opensm_guid: .*/opensm_guid: "0x0002c90300000002"/' ~/ansible/inventory/host_vars/storage-01.yml
  grep -E "become_exe|opensm_guid" ~/ansible/ansible.cfg ~/ansible/inventory/host_vars/storage-01.yml
else echo "STOP: wrong node, run this on storage-01"; fi
```

`ssh-copy-id` asks for eagle's login password once (typed at its prompt). The public copy carries an example OpenSM GUID; the `sed` line restores the real one. `ansible.cfg` must contain `become_exe = sudo.ws`: Ubuntu 26.04's default sudo (sudo-rs) wraps Ansible's prompt and `-K` times out.

## 17.2 First runs

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  cd ~/ansible
  ansible all -m ping                                            # both SUCCESS / pong
  ansible-playbook playbooks/health.yml 2>&1 | grep -E "FAIL|All checks|failed -"
  ansible-playbook playbooks/baseline.yml -K --check --diff      # preview only
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `All checks passed` (23 checks). Read every `changed` in the preview before applying: on a fresh rebuild they are the settings still missing; on a built lab, `changed=0`. Apply with `ansible-playbook playbooks/baseline.yml -K`. The sudo password is typed only at the `BECOME password:` prompt.

---

# 18. Alert Rules and Alertmanager → Slack

## 18.1 Slack workspace and webhook (browser)

1. slack.com → create a private workspace (free plan) and channel **`#lab-alerts`**.
2. api.slack.com/apps → **Create New App** → **Pick features** → bot scope **`incoming-webhook`** → no events → **Create and Install** → choose `#lab-alerts` → **Allow**. Name: `Alertmanager`.
3. **Incoming Webhooks** → copy the Webhook URL (**Copy** button; never a screenshot of this page). If the URL is ever exposed: delete the webhook row and **Add New Webhook** (the old URL stops working).

## 18.2 Store the URL as a secret

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  mkdir -p ~/.secrets && chmod 700 ~/.secrets
  read -rs -p "Paste the Slack webhook URL, then press Enter: " SLACK_URL; echo
  printf '%s' "$SLACK_URL" > ~/.secrets/slack-webhook-url && chmod 600 ~/.secrets/slack-webhook-url; unset SLACK_URL
  grep -q '^https://hooks.slack.com/services/' ~/.secrets/slack-webhook-url && echo "saved: format OK"
  curl -s -X POST -H 'Content-type: application/json' --data '{"text":"storage-01 webhook test"}' "$(cat ~/.secrets/slack-webhook-url)"; echo
  kubectl create secret generic alertmanager-slack -n monitoring \
    --from-file=webhook-url="$HOME/.secrets/slack-webhook-url" --dry-run=client -o yaml | kubectl apply -f -
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `saved: format OK`, `ok`, the test message in `#lab-alerts`, `secret/alertmanager-slack created`.

## 18.3 Lab alert rules

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
cat > ~/lab-alerts.yaml <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: lab-alerts
  namespace: monitoring
spec:
  groups:
    - name: lab.rules
      rules:
        - alert: LabTargetDown
          expr: |
            up{job=~"node_exporter|nvidia_gpu|dcgm-exporter", instance!~"192.168.50.20:.+"} == 0
          for: 2m
          labels:
            severity: critical
          annotations:
            summary: "{{ $labels.job }} on {{ $labels.instance }} is down"
            description: "Prometheus has not been able to scrape {{ $labels.instance }} (job {{ $labels.job }}) for 2 minutes."
        - alert: InfiniBandPortDown
          expr: |
            node_infiniband_state_id != 4
          for: 2m
          labels:
            severity: critical
          annotations:
            summary: "{{ $labels.device }} port {{ $labels.port }} on {{ $labels.instance }} is not Active"
            description: "Port state is {{ $value }} (4 = Active). Check the DAC cable, ibstat, and OpenSM on storage-01."
        - alert: GPUHot
          expr: |
            max by (gpu) (DCGM_FI_DEV_GPU_TEMP_CELSIUS) > 80
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "GPU {{ $labels.gpu }} at {{ $value }} °C"
            description: "GPU temperature has been above 80 °C for 5 minutes."
        - alert: RootFilesystemFull
          expr: |
            (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}) * 100 > 85
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "Root filesystem on {{ $labels.instance }} is {{ printf \"%.0f\" $value }}% full"
            description: "Above 85% for 10 minutes. Check sudo du -xh --max-depth=1 / | sort -h: /var/log/opensm* (looping SM), then Ollama models on eagle (ollama list)."
        - alert: RootFilesystemFillingUp
          expr: |
            predict_linear(node_filesystem_avail_bytes{mountpoint="/"}[6h], 24 * 3600) < 0
            and node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"} < 0.40
          for: 30m
          labels:
            severity: warning
          annotations:
            summary: "Root filesystem on {{ $labels.instance }} will be full within 24 hours"
            description: "Free space is falling fast. Check sudo du -xh --max-depth=1 / | sort -h, starting with /var/log."
        - alert: DatapoolFull
          expr: |
            (1 - node_filesystem_avail_bytes{mountpoint="/datapool"} / node_filesystem_size_bytes{mountpoint="/datapool"}) * 100 > 80
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "datapool is {{ printf \"%.0f\" $value }}% full"
            description: "ZFS performance drops when a pool is nearly full."
        - alert: ZFSPoolDegraded
          expr: |
            node_zfs_zpool_state{state!="online"} == 1
          for: 1m
          labels:
            severity: critical
          annotations:
            summary: "ZFS pool {{ $labels.zpool }} on {{ $labels.instance }} is {{ $labels.state }}"
            description: "Run zpool status -x on storage-01."
EOF
  kubectl apply --dry-run=server -f ~/lab-alerts.yaml && kubectl apply -f ~/lab-alerts.yaml
else echo "STOP: wrong node, run this on storage-01"; fi
```

Check after 1–3 minutes (the operator and reloader are not instant):

```bash
if [ "$(hostname)" = "storage-01" ]; then
  curl -s http://192.168.50.12:30090/api/v1/rules > /tmp/rules.json
  python3 - <<'EOF'
import json
for g in json.load(open("/tmp/rules.json"))["data"]["groups"]:
    if g["name"] == "lab.rules":
        for r in g["rules"]:
            print(f'  {r["name"]:20} health={r["health"]:4} state={r["state"]}')
EOF
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** seven rules, `health=ok`, `state=inactive`.

## 18.4 Alertmanager receivers and routes

The `n8n-triage` receiver posts to n8n (Phase 19); until n8n exists those deliveries simply fail and are logged, while Slack works. The **catch-all `slack-lab` route at the end is required**: once a child route matches, the top-level receiver is no longer used.

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
cat > ~/kps-alerting.yaml <<'EOF'
# Alertmanager -> Slack #lab-alerts
# The webhook URL is never in this file: it comes from the Kubernetes secret
# "alertmanager-slack", mounted by the operator under /etc/alertmanager/secrets/.
alertmanager:
  alertmanagerSpec:
    externalUrl: http://192.168.50.12:30903
    secrets:
      - alertmanager-slack
  config:
    global:
      resolve_timeout: 5m
    route:
      receiver: slack-lab
      group_by: [alertname, instance]
      group_wait: 30s
      group_interval: 5m
      repeat_interval: 4h
      routes:
        - receiver: n8n-triage
          matchers:
            - alertname !~ "Watchdog|InfoInhibitor"
          continue: true
        - receiver: "null"
          matchers:
            - alertname = "Watchdog"
        - receiver: "null"
          matchers:
            - alertname = "InfoInhibitor"
        - receiver: slack-lab
    inhibit_rules:
      - source_matchers:
          - severity = "critical"
        target_matchers:
          - severity =~ "warning|info"
        equal: [namespace, alertname]
      - source_matchers:
          - severity = "warning"
        target_matchers:
          - severity = "info"
        equal: [namespace, alertname]
      - source_matchers:
          - alertname = "InfoInhibitor"
        target_matchers:
          - severity = "info"
        equal: [namespace]
    receivers:
      - name: "null"
      - name: n8n-triage
        webhook_configs:
          - url: http://n8n.apps.svc.cluster.local:5678/webhook/alertmanager
            send_resolved: false
            max_alerts: 5
      - name: slack-lab
        slack_configs:
          - api_url_file: /etc/alertmanager/secrets/alertmanager-slack/webhook-url
            send_resolved: true
            color: '{{ if eq .Status "firing" }}danger{{ else }}good{{ end }}'
            title: '{{ if eq .Status "firing" }}[FIRING]{{ else }}[RESOLVED]{{ end }} {{ .CommonLabels.alertname }}'
            text: |-
              {{ if eq .Status "firing" }}{{ range .Alerts }}*{{ .Labels.severity | toUpper }}*  {{ .Annotations.summary }}
              {{ .Annotations.description }}
              {{ end }}{{ else }}{{ range .Alerts }}:white_check_mark: Recovered: {{ .Labels.alertname }} on {{ .Labels.instance }}
              {{ end }}{{ end }}
EOF
  helm upgrade kps prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring \
    -f ~/kps-values.yaml -f ~/kps-alerting.yaml --dry-run > /dev/null && echo "dry run OK"
  helm upgrade kps prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring \
    -f ~/kps-values.yaml -f ~/kps-alerting.yaml | grep -E "^(STATUS|REVISION)"
else echo "STOP: wrong node, run this on storage-01"; fi
```

`~/kps-values.yaml` (Phase 10.4) is the base and `~/kps-alerting.yaml` is stacked on top; always upgrade with both files and the pinned chart version. (On the as-built lab the base was saved as `~/kps-values-current.yaml` with `helm get values`; it holds the same settings.) Check the routing after a minute:

```bash
if [ "$(hostname)" = "storage-01" ]; then
  for a in LabTargetDown Watchdog; do
    printf "%-14s -> " $a
    kubectl exec -n monitoring alertmanager-kps-kube-prometheus-stack-alertmanager-0 -c alertmanager -- \
      amtool config routes test --config.file=/etc/alertmanager/config_out/alertmanager.env.yaml alertname=$a severity=critical
  done
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `LabTargetDown -> n8n-triage,slack-lab` and `Watchdog -> null`. If the first test shows old routes, wait a minute: the reload is not immediate.

## 18.5 End-to-end test

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  sudo systemctl stop prometheus-node-exporter && echo "$(date +%T) STOPPED"
  sleep 210
  sudo systemctl start prometheus-node-exporter && echo "$(date +%T) STARTED"
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected in `#lab-alerts`:** red `[FIRING] LabTargetDown` about 2¼ minutes after the stop, green `[RESOLVED] … ✅ Recovered` within 5 minutes of the restart. For planned maintenance, add a **Silence** in the Alertmanager UI instead.

---

# 19. n8n with AI Alert Triage

## 19.1 Storage, key, deployment

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  sudo zfs create datapool/n8n && sudo chown 1000:1000 /datapool/n8n
  umask 077; [ -s ~/.secrets/n8n-encryption-key ] || openssl rand -hex 32 > ~/.secrets/n8n-encryption-key
  kubectl create secret generic n8n-secrets -n apps \
    --from-file=encryption-key="$HOME/.secrets/n8n-encryption-key" --dry-run=client -o yaml | kubectl apply -f -
cat > ~/n8n.yaml <<'EOF'
# n8n workflow automation - namespace apps, data on ZFS (datapool/n8n) on storage-01
apiVersion: v1
kind: PersistentVolume
metadata:
  name: n8n-data
spec:
  capacity:
    storage: 5Gi
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-zfs
  local:
    path: /datapool/n8n
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - key: kubernetes.io/hostname
              operator: In
              values: [storage-01]
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: n8n-data
  namespace: apps
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: local-zfs
  volumeName: n8n-data
  resources:
    requests:
      storage: 5Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: n8n
  namespace: apps
  labels:
    app: n8n
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: n8n
  template:
    metadata:
      labels:
        app: n8n
    spec:
      nodeSelector:
        kubernetes.io/hostname: storage-01
      securityContext:
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
      containers:
        - name: n8n
          image: docker.n8n.io/n8nio/n8n:2.27.4
          ports:
            - name: http
              containerPort: 5678
          env:
            - name: N8N_ENCRYPTION_KEY
              valueFrom:
                secretKeyRef:
                  name: n8n-secrets
                  key: encryption-key
            - name: N8N_PORT
              value: "5678"
            - name: N8N_PROTOCOL
              value: http
            - name: WEBHOOK_URL
              value: http://192.168.50.12:30678/
            - name: N8N_SECURE_COOKIE
              value: "false"
            - name: GENERIC_TIMEZONE
              value: America/Los_Angeles
            - name: TZ
              value: America/Los_Angeles
            - name: N8N_DIAGNOSTICS_ENABLED
              value: "false"
            - name: N8N_PERSONALIZATION_ENABLED
              value: "false"
            - name: N8N_VERSION_NOTIFICATIONS_ENABLED
              value: "false"
          volumeMounts:
            - name: data
              mountPath: /home/node/.n8n
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 1Gi
          readinessProbe:
            httpGet:
              path: /healthz
              port: http
            initialDelaySeconds: 20
            periodSeconds: 10
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            initialDelaySeconds: 60
            periodSeconds: 30
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: n8n-data
---
apiVersion: v1
kind: Service
metadata:
  name: n8n
  namespace: apps
spec:
  type: NodePort
  selector:
    app: n8n
  ports:
    - name: http
      port: 5678
      targetPort: http
      nodePort: 30678
EOF
  kubectl apply --dry-run=server -f ~/n8n.yaml && kubectl apply -f ~/n8n.yaml
  kubectl rollout status deployment/n8n -n apps --timeout=300s
  curl -s -o /dev/null -w "n8n HTTP %{http_code}\n" http://192.168.50.12:30678/healthz
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** rollout complete, `n8n HTTP 200`. **Back up `~/.secrets/n8n-encryption-key`** outside the lab: without it, credentials stored in n8n cannot be decrypted. Then open `http://192.168.50.12:30678` and create the owner account; leave MCP access off.

Check that n8n reaches Ollama from inside the pod:

```bash
if [ "$(hostname)" = "storage-01" ]; then
  kubectl exec -n apps deploy/n8n -- node -e 'fetch("http://192.168.50.11:11434/api/tags").then(r=>r.json()).then(j=>console.log(j.models.map(m=>m.name).join(" "))).catch(e=>console.log("NOT reachable:", e.message))'
else echo "STOP: wrong node, run this on storage-01"; fi
```

## 19.2 Slack bot "Lab Assistant" (browser)

1. api.slack.com/apps → **Create New App** → **Pick features**, name `Lab Assistant`, your workspace → bot scope **`chat:write`** only → no events → **Create and Install** → **Allow**.
2. Copy the **Bot token** (`xoxb-…`) with the copy icon, straight into n8n (19.3). It is not needed anywhere else.
3. In Slack: `#lab-alerts` → type `/invite` → **Add agents and apps to this channel** → Lab Assistant → **Add**. Without this the Slack node fails with `not_in_channel`.

## 19.3 Import and publish the workflow (browser)

1. n8n → new workflow → **⋯ → Import from File** → `alerting/n8n-lab-alert-triage.json` from the GitHub showcase.
2. **Post to #lab-alerts** → Credential → **Create new credential** → Access Token = the bot token; Signature Secret empty; allowed domains `slack.com` → **Save** (connection tested). Check **Options → Include Link to Workflow** is **off**.
3. **Ctrl+S**, then **Publish** and confirm the version dialog. The production webhook does not exist until the workflow is published.

## 19.4 Test

### ▶ storage-01

```bash
if [ "$(hostname)" = "storage-01" ]; then
  curl -s -w "\nn8n webhook HTTP %{http_code}\n" -X POST http://192.168.50.12:30678/webhook/alertmanager -H 'Content-Type: application/json' \
    -d '{"status":"firing","alerts":[{"status":"firing","labels":{"alertname":"LabTargetDown","severity":"critical","instance":"192.168.50.12:9100","job":"node_exporter"},"annotations":{"summary":"node_exporter on 192.168.50.12:9100 is down","description":"Prometheus has not been able to scrape 192.168.50.12:9100 (job node_exporter) for 2 minutes."}}]}'
else echo "STOP: wrong node, run this on storage-01"; fi
```

**Expected:** `{"message":"Workflow was started"}`, `HTTP 200`, then a `🤖 AI triage: LabTargetDown` message from Lab Assistant with three node-exporter checks (`systemctl status prometheus-node-exporter` first) and the line "Generated by gemma4 on eagle. Verify before acting." `404 … not registered` means the workflow is not published (a browser `GET` always shows this message). An empty answer means `think: false` is missing in the Ollama node. Finally repeat the end-to-end test of 18.5: the triage message follows the red alert within seconds.

---

# Change Log

| Revision | Date | Changes |
| :--- | :--- | :--- |
| 1.0 | 7 Dec 2026 | First version: complete rebuild procedure from bare metal (OS, networking, ConnectX-3, OpenSM, GPU driver, ZFS/NFS, Kubernetes, GPU in Kubernetes, CSI, Headlamp, kube-prometheus-stack, DCGM Exporter, Tailscale, Claude Code, acceptance checks, InfiniBand bring-up). Values as built on 7 December 2026. |
| 1.2 | 8 Dec 2026 | Every command block now uses the `if … then … else STOP; fi` hostname guard (63 blocks); reference values add RDMA device names and HCA slot width; storage-01 node exporter waits for the network (boot-order fix); Phase 16 rewritten from the real bring-up (link checks, jumbo-frame ping, perftest with `ibp4s0`/`ibp5s0`, PCIe width, RoCE GIDs, as-built results); new Phase 17 Ansible (sudo-rs `become_exe`), Phase 18 alert rules and Alertmanager → Slack (secret-file webhook, catch-all route, `amtool` check, end-to-end test), Phase 19 n8n with gemma4 triage (Lab Assistant bot, publish step); acceptance checks and service map updated. |
| 1.3 | 9 Dec 2026 | Phase 3.4: OpenSM with `-L 100 -e` (log capped at 100 MB), rules for OpenSM instances (InfiniBand ports only, restart after a port-type change or `mlx4` reload, one enabled instance per node). Alert rules: new `RootFilesystemFillingUp`; `RootFilesystemFull` points to `/var/log/opensm*`. 10 Dec: `TimeoutStopSec=10` in the OpenSM unit. |
| 1.1 | 7 Dec 2026 | New Phase 14: Ollama bound to the management network (one model loaded, 8k context, VRAM overhead) and Open WebUI deployed on Kubernetes (namespace `apps`, ZFS local volume, NodePort 30080), first-login settings and laptop retirement; acceptance checks and service map updated; former Phases 14–15 renumbered 15–16. |
