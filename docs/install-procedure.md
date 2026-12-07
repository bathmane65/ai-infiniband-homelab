---
title: "Home Lab — Install and Deployment Procedure"
subtitle: "Rebuild the lab from bare metal to a monitored GPU Kubernetes cluster, step by step"
author: "Athman Benhamena"
date: "Revision 1.0 — 7 December 2026 — companion to the Architecture document rev 1.6"
---

# 0. How to Use This Procedure

This document rebuilds the whole lab in the order it must be done. The values are the as-built values of 7 December 2026 (see the Architecture document, rev 1.6, for the reasons behind each choice).

**Rules used in every step**

1. **Every command block names the machine it runs on** in its heading (`▶ eagle`, `▶ storage-01`, `▶ ubnvme`) and starts with a hostname guard:

    ```bash
    [ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
    ```

    If the guard prints `STOP`, press **Ctrl+C** and move to the right machine. Commands ran on the wrong node several times while the lab was built; this line exists because of that.

2. **No placeholders.** Where eagle and storage-01 need different values, there are two blocks with the exact values. Never type text in `< >` literally.
3. **Secrets are never typed on the command line or pasted into chats.** Passwords are read with `read -s`; tokens are written to files with mode 600.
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
| 14 | Final acceptance checks | all |
| 15 | InfiniBand bring-up (when the DACs are connected) | eagle, storage-01 |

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
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop net-tools ethtool pciutils nfs-common \
  rdma-core infiniband-diags ibverbs-utils perftest docker.io prometheus-node-exporter
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop net-tools ethtool pciutils \
  rdma-core infiniband-diags ibverbs-utils perftest opensm docker.io prometheus-node-exporter \
  zfsutils-linux nfs-kernel-server python3
```

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y curl gpg ca-certificates vim htop nfs-common docker.io docker-compose-v2
sudo usermod -aG docker athman      # log out and in again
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
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -t ed25519 -C "athman@ubnvme"   # set a passphrase: the laptop is portable
ssh-copy-id athman@192.168.50.11
ssh-copy-id athman@192.168.50.12
```

Run this after Phase 2 (the management addresses must exist). Key-only SSH (`PasswordAuthentication no`) is applied at the end, together with the firewall (open item in the Architecture document).

---

# 2. Host Networking (eagle, storage-01)

Goal: `mgmt0` and `rail1` are named by MAC, NetworkManager is the only configuration owner, only Wi-Fi has a default route.

## 2.1 Stable interface names

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
printf '[Match]\nMACAddress=02:00:00:00:50:11\n\n[Link]\nName=mgmt0\n' | sudo tee /etc/systemd/network/10-mgmt0.link
printf '[Match]\nMACAddress=02:00:00:00:20:01\n\n[Link]\nName=rail1\n'  | sudo tee /etc/systemd/network/10-rail1.link
sudo update-initramfs -u
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
printf '[Match]\nMACAddress=02:00:00:00:50:12\n\n[Link]\nName=mgmt0\n' | sudo tee /etc/systemd/network/10-mgmt0.link
printf '[Match]\nMACAddress=02:00:00:00:20:02\n\n[Link]\nName=rail1\n'  | sudo tee /etc/systemd/network/10-rail1.link
sudo update-initramfs -u
```

`rail1` only exists after Phase 3 sets port 2 to Ethernet; the `.link` file waits for it.

## 2.2 One configuration owner

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
printf '[main]\nno-auto-default=*\n' | sudo tee /etc/NetworkManager/conf.d/no-auto-default.conf
ls /etc/netplan/
# Move away every installer file except 01-network-manager-all.yaml and NetworkManager's 90-NM-*.yaml:
[ -f /etc/netplan/00-installer-config.yaml ] && sudo mv /etc/netplan/00-installer-config.yaml /root/00-installer-config.yaml.bak
sudo netplan generate
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
printf '[main]\nno-auto-default=*\n' | sudo tee /etc/NetworkManager/conf.d/no-auto-default.conf
sudo mkdir -p /root/netplan-backup
for f in 00-installer-config.yaml 60-roce-lab.yaml; do
  [ -f /etc/netplan/$f ] && sudo mv /etc/netplan/$f /root/netplan-backup/
done
sudo netplan generate
sudo systemctl disable --now systemd-networkd.service systemd-networkd.socket
```

## 2.3 Management connection

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address 02:00:00:00:50:11 \
  ipv4.method manual ipv4.addresses 192.168.50.11/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10
sudo reboot
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address 02:00:00:00:50:12 \
  ipv4.method manual ipv4.addresses 192.168.50.12/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10
sudo reboot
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
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -d 05:00.0 query" | grep LINK_TYPE
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -d 04:00.0 query" | grep LINK_TYPE
```

**Expected:** `LINK_TYPE_P1 VPI(3)` and `LINK_TYPE_P2 VPI(3)`. If a port shows `ETH(2)` or `IB(1)`, set VPI on that node and reboot. Example for storage-01 (use `05:00.0` on eagle):

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -y -d 04:00.0 set LINK_TYPE_P1=3 LINK_TYPE_P2=3"
sudo reboot
```

## 3.2 Pin the port types (driver option and service)

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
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
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo nmcli con add type infiniband ifname ibp5s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.1/24 ipv4.never-default yes ipv6.method disabled
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.1/24 ipv4.never-default yes ipv6.method disabled
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo nmcli con add type infiniband ifname ibp4s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.2/24 ipv4.never-default yes ipv6.method disabled
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.2/24 ipv4.never-default yes ipv6.method disabled
```

**Check:** `nmcli con show` lists only Wi-Fi, `mgmt-lan`, `ib-rail0`, `rail1`, `lo`. `ip -br addr | grep 192.168.50` shows the management address **only on `mgmt0`**.

## 3.4 OpenSM bound to rail 0 (storage-01)

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo tee /etc/systemd/system/opensm@.service >/dev/null <<'EOF'
[Unit]
Description=OpenSM for port GUID %i
After=network.target mlx4-port-types.service

[Service]
ExecStart=/usr/sbin/opensm -g %i -p 10 -f /var/log/opensm-%i.log
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl disable --now opensm
sudo systemctl enable --now opensm@0x0002c90300000002
```

**Check:** `systemctl status opensm@0x0002c90300000002 --no-pager` is active. Without cables the log says `SM port is down`, which is expected. Link tests are in Phase 15.

---

# 4. eagle: GPU Driver and Backup Disk

## 4.1 NVIDIA driver

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo ubuntu-drivers list            # shows the recommended nvidia-driver package
sudo ubuntu-drivers install
sudo reboot
```

**Check:** `nvidia-smi` shows the RTX 3060, driver 595.x (as built: 595.112.07, CUDA 13.2).

## 4.2 Backup disk `/data`

The second NVMe (`nvme1n1`) holds backups only; it is mounted by UUID with `nofail` so a missing disk never blocks the boot.

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
sudo mkdir -p /data
grep -q 00000000-0000-0000-0000-000000000000 /etc/fstab || \
  echo 'UUID=00000000-0000-0000-0000-000000000000  /data  ext4  defaults,noatime,nofail  0 2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload && sudo mount -a && df -h /data
```

On a brand-new disk, create the partition and filesystem first (`sudo parted /dev/nvme1n1 mklabel gpt mkpart data ext4 0% 100%`, `sudo mkfs.ext4 /dev/nvme1n1p1`), then use the new UUID from `blkid`.

---

# 5. Storage: ZFS and NFS

## 5.1 ZFS pool and datasets

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
ls -l /dev/disk/by-id/ | grep T-FORCE        # confirm both SSDs before creating the pool
sudo zpool create -o ashift=12 -o autotrim=on -O compression=zstd -O atime=off -O xattr=sa \
  datapool \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000A \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000B
for d in k8s datasets backups claude monitoring; do sudo zfs create datapool/$d; done
sudo chown athman:athman /datapool/claude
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
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
sudo tee /etc/exports >/dev/null <<'EOF'
/datapool/k8s 192.168.50.0/24(rw,sync,no_subtree_check,no_root_squash) 10.10.10.0/24(rw,sync,no_subtree_check,no_root_squash)
/datapool/claude 192.168.50.0/24(rw,sync,no_subtree_check,root_squash)
EOF
sudo exportfs -ra && sudo exportfs -v
```

## 5.3 Claude share on ubnvme

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
mkdir -p ~/claude
grep -q datapool/claude /etc/fstab || echo '192.168.50.12:/datapool/claude  /home/athman/claude  nfs  nfsvers=4.2,_netdev,nofail,x-systemd.automount  0 0' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload && ls ~/claude && touch ~/claude/.write-test && rm ~/claude/.write-test && echo "claude share OK"
```

## 5.4 Second copy of eagle's backups (any time)

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
rsync -aH --info=progress2 /data/backups /data/Lexar_backup athman@storage-01:/datapool/backups/
```

(Needs write access for `athman` on `/datapool/backups`: on storage-01 run `sudo chown athman:athman /datapool/backups` once.)

---

# 6. Kubernetes Cluster

Kubernetes v1.37 with kubeadm, containerd, Flannel on `mgmt0`. storage-01 is the control plane and also runs pods; eagle is the GPU worker.

## 6.1 Prerequisites (both nodes)

The two blocks are identical except the `--node-ip` line.

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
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
```

`--force-confold` keeps `/etc/default/kubelet`. If a package prompt ever asks about that file, answer **N** (keep the current version).

**Check (each node):** `cat /etc/default/kubelet` shows its own IP (`.12` on storage-01, `.11` on eagle).

## 6.2 Control plane

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

The join line contains a secret token: it is written to a file, not printed. Copy it to eagle with `scp` and delete it after the join.

## 6.3 Join eagle

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
scp athman@storage-01:join-command.txt /tmp/join-command.txt
sudo bash /tmp/join-command.txt && rm -f /tmp/join-command.txt
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
rm -f ~/join-command.txt
kubectl label node eagle node-role.kubernetes.io/worker= gpu=rtx3060
kubectl get nodes -o wide
```

**Check:**

- `kubectl get nodes -o wide`: both `Ready`, INTERNAL-IP `192.168.50.12` and `192.168.50.11`.
- `kubectl get pods -A | grep -v Running`: only the header line.
- DNS test: `kubectl run dnstest --rm -it --image=busybox:1.36 --restart=Never -- nslookup kubernetes.default.svc.cluster.local` returns `10.96.0.1`. Use the full name: busybox `nslookup` ignores search domains.

## 6.4 kubectl on ubnvme (optional)

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
sudo snap install kubectl --classic
mkdir -p ~/.kube && scp athman@storage-01:.kube/config ~/.kube/config && chmod 600 ~/.kube/config
kubectl get nodes
```

---

# 7. GPU in Kubernetes

## 7.1 NVIDIA Container Toolkit

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
sudo apt update && sudo apt install -y nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=containerd --set-as-default
sudo systemctl restart containerd
nvidia-ctk --version
```

**Check:** a drop-in exists in `/etc/containerd/conf.d/` (as built: `99-nvidia.toml`) and `systemctl status nvidia-cdi-refresh` is present (regenerates the GPU description after driver updates).

## 7.2 NVIDIA device plugin

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl apply -f https://raw.githubusercontent.com/NVIDIA/k8s-device-plugin/v0.20.2/deployments/static/nvidia-device-plugin.yml
kubectl -n kube-system patch ds nvidia-device-plugin-daemonset --type merge \
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"gpu":"rtx3060"}}}}}'
sleep 30
kubectl -n kube-system get pods -l name=nvidia-device-plugin-ds -o wide
kubectl get node eagle -o jsonpath='{.status.capacity.nvidia\.com/gpu}{"\n"}'
```

**Expected:** one device-plugin pod, on eagle; capacity `1`. Without the `nodeSelector` the plugin crash-loops on storage-01 (no GPU).

## 7.3 GPU test pod

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl run gpu-test --rm -it --restart=Never --image=nvcr.io/nvidia/cuda:13.0.0-base-ubuntu24.04 \
  --overrides='{"spec":{"nodeSelector":{"gpu":"rtx3060"},"containers":[{"name":"gpu-test","image":"nvcr.io/nvidia/cuda:13.0.0-base-ubuntu24.04","command":["nvidia-smi"],"resources":{"limits":{"nvidia.com/gpu":1}}}]}}'
```

**Expected:** `nvidia-smi` output showing the RTX 3060. Any CUDA base image whose CUDA version is not newer than the driver's works.

Ollama runs on eagle **outside** Kubernetes and uses VRAM the scheduler cannot see: unload models (`ollama stop MODEL`) before large GPU pods.

---

# 8. Helm, NFS CSI Driver and Default StorageClass

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

**Check:** create a 1 Gi ReadWriteMany claim, write a file from a pod on eagle, see it under `/datapool/k8s/` on storage-01, delete the claim and see its folder disappear. Folders outside `/datapool/k8s` are never touched.

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

---

# 9. Headlamp (Kubernetes Web UI)

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo update
helm install headlamp headlamp/headlamp -n kube-system --set service.type=NodePort --set service.nodePort=32554
kubectl -n kube-system get svc headlamp
kubectl get clusterrolebinding | grep headlamp            # chart binds its account to cluster-admin
kubectl -n kube-system create token headlamp --duration=720h > ~/headlamp-token.txt && chmod 600 ~/headlamp-token.txt
```

Open `http://192.168.50.12:32554` and log in with the token: `cat ~/headlamp-token.txt` on storage-01, copy and paste it straight into the login box. Never paste it into a chat or a note. Renew every 30 days with the same `create token` line. If a token leaks: `kubectl -n kube-system delete sa headlamp` then `helm upgrade headlamp headlamp/headlamp -n kube-system --reuse-values` (cancels every token of that account).

---

# 10. Monitoring (kube-prometheus-stack)

All monitoring pods run on storage-01 (always on), with data on local ZFS volumes. Hosts keep their own node exporters, scraped as extra jobs.

## 10.1 Host node exporters

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
echo 'ARGS="--web.listen-address=192.168.50.12:9100"' | sudo tee /etc/default/prometheus-node-exporter
sudo systemctl restart prometheus-node-exporter
sleep 5; curl -s http://192.168.50.12:9100/metrics | grep -c '^node_zfs'     # more than 0
```

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
echo 'ARGS="--web.listen-address=192.168.50.11:9100"' | sudo tee /etc/default/prometheus-node-exporter
sudo systemctl restart prometheus-node-exporter
sleep 5; curl -s http://192.168.50.11:9100/metrics | grep -c '^node_cpu'
```

### ▶ ubnvme

ubnvme runs node exporter in Docker (`~/monitoring-stack/docker-compose.yml`, service `node-exporter`, port 9100). On a fresh laptop, this is the only service needed:

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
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
```

(The as-built laptop file still lists the old `prometheus` and `grafana` services; their containers were removed. Do not run `docker compose up -d` there until those services are deleted from the file.)

## 10.2 Local volumes on the ZFS pool

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

The three PV sizes are different on purpose: each claim (50, 2, 5 Gi) can only bind to its own volume.

## 10.3 Namespace and Grafana admin secret

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl create namespace monitoring
read -s -p "New Grafana admin password: " GPW; echo
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin --from-literal=admin-password="$GPW"
unset GPW
```

## 10.4 Values file

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

The `*SelectorNilUsesHelmValues: false` lines make Prometheus pick up **every** ServiceMonitor, PodMonitor and rule in the cluster, not only those labelled by this release. DCGM (Phase 11) relies on it. The `nvidia_gpu` job is the older custom exporter on eagle; leave it out if that exporter is not installed.

## 10.5 Install and verify

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm install kps prometheus-community/kube-prometheus-stack -n monitoring -f ~/kps-values.yaml
```

Wait 2–3 minutes (images download; readiness probes fail for the first seconds, which is normal), then:

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl -n monitoring get pods -o wide           # all on storage-01: prometheus 2/2, alertmanager 2/2, grafana 3/3, operator 1/1, ksm 1/1
kubectl -n monitoring get pvc                    # 3 claims Bound to monitoring-* volumes
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login     # grafana 200
curl -s http://192.168.50.12:30090/api/v1/targets | grep -o '"health":"[a-z]*"' | sort | uniq -c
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
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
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
```

No RuntimeClass is needed: the NVIDIA runtime is containerd's default on eagle (Phase 7.1).

**Wait about 2 minutes** (the readiness probe starts after ~45 s), then:

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl -n monitoring get pods -l app.kubernetes.io/name=dcgm-exporter -o wide        # 1/1 Running on eagle
kubectl -n monitoring get servicemonitor dcgm-exporter -o jsonpath='{.spec.endpoints[0].interval} {.spec.endpoints[0].scrapeTimeout}{"\n"}'   # 30s 25s
curl -s http://192.168.50.12:30090/api/v1/scrape_pools | tr ',' '\n' | grep -i dcgm     # serviceMonitor/monitoring/dcgm-exporter/0
curl -s -G http://192.168.50.12:30090/api/v1/query --data-urlencode 'query=DCGM_FI_DEV_GPU_TEMP_CELSIUS' ; echo
curl -s -G http://192.168.50.12:30090/api/v1/query --data-urlencode 'query=count by (__name__) ({__name__=~"DCGM_.*"})' | grep -o '"__name__":"[^"]*"'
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
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
kubectl run gpu-burn --rm -it --restart=Never --image=nvcr.io/nvidia/k8s/cuda-sample:nbody \
  --overrides='{"spec":{"nodeSelector":{"gpu":"rtx3060"},"containers":[{"name":"gpu-burn","image":"nvcr.io/nvidia/k8s/cuda-sample:nbody","args":["-benchmark","-numbodies=2000000"],"resources":{"limits":{"nvidia.com/gpu":1}}}]}}'
```

As built: GPU 100 %, ~72 °C peak, ~170 W, PCIe replays 0. (`gpu-burn` is only the pod's name; it is not a program to install.)

---

# 12. Tailscale Remote Access

## 12.1 Install and join (all three machines)

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
```

### ▶ storage-01 (also the subnet router)

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
curl -fsSL https://tailscale.com/install.sh | sh
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee /etc/sysctl.d/99-tailscale.conf && sudo sysctl --system
sudo tailscale up --advertise-routes=192.168.50.0/24
```

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --accept-routes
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
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
tailscale status
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login     # 200 through the tailnet
ssh athman@storage-01 hostname
```

As-built tailnet addresses: eagle `100.64.0.11`, storage-01 `100.64.0.12`, ubnvme `100.64.0.20`.

---

# 13. Claude Code on ubnvme

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
curl -fsSL https://claude.ai/install.sh | bash
claude --version
cp ~/claude/Home_Lab_AI_InfiniBand_Cluster.md ~/claude/CLAUDE.md 2>/dev/null || echo "copy the latest lab document to ~/claude/CLAUDE.md"
cd ~/claude && claude
```

Sign in with the Claude subscription at the first start. Keep "ask before commands and edits" on. If `claude` exits right after an automatic update, start it again; `claude doctor` checks the installation. Replace `~/claude/CLAUDE.md` after each revision of the Architecture document.

---

# 14. Final Acceptance Checks

## 14.1 Per node

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
ip -br addr | grep -E 'mgmt0|rail1|ibp'          # 192.168.50.11, 10.10.20.1, 10.10.10.1
ip route | grep default                            # only via wlp7s0
cat /sys/bus/pci/devices/0000:05:00.0/mlx4_port{1,2}     # ib / eth
nvidia-smi --query-gpu=name,driver_version,temperature.gpu --format=csv
df -h /data
tailscale status | head -3
```

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
ip -br addr | grep -E 'mgmt0|rail1|ibp'          # 192.168.50.12, 10.10.20.2, 10.10.10.2
ip route | grep default                            # only via wlp6s0
cat /sys/bus/pci/devices/0000:04:00.0/mlx4_port{1,2}     # ib / eth
systemctl is-active opensm@0x0002c90300000002      # active
zpool status -x                                    # all pools are healthy
sudo exportfs -v | grep datapool
kubectl get nodes                                  # both Ready
kubectl get pods -A | grep -v Running              # header line only
kubectl -n monitoring get pods
curl -s http://192.168.50.12:30090/api/v1/targets | grep -o '"health":"[a-z]*"' | sort | uniq -c
```

### ▶ ubnvme

```bash
[ "$(hostname)" = "ubnvme" ] || echo "STOP: wrong node, run this on ubnvme"
mount | grep datapool/claude
docker compose -f ~/monitoring-stack/docker-compose.yml ps    # node-exporter Up
curl -s -o /dev/null -w 'grafana %{http_code}\n' http://192.168.50.12:30300/login
curl -s -o /dev/null -w 'headlamp %{http_code}\n' http://192.168.50.12:32554/
```

## 14.2 Service map

| Service | URL | Login |
| :--- | :--- | :--- |
| Grafana | `http://192.168.50.12:30300` | `admin` + password from secret `monitoring/grafana-admin` |
| Prometheus | `http://192.168.50.12:30090` | none (management network / tailnet only) |
| Alertmanager | `http://192.168.50.12:30903` | none |
| Headlamp | `http://192.168.50.12:32554` | token in `~/headlamp-token.txt` (storage-01) |
| Kubernetes API | `https://192.168.50.12:6443` | `~/.kube/config` |
| Open WebUI | `http://192.168.50.20:3000` | own account |

## 14.3 Still to do after the build

Alertmanager phone alerts; firewall (`ufw`) on all machines and SSH hardening; BIOS *Restore on AC power loss → On*; unattended security updates without reboot; ZFS mirrors when the new SSDs arrive. See *Open Items* in the Architecture document.

---

# 15. InfiniBand Bring-up (when the DACs are connected)

Cabling: HCA **port 1 ↔ port 1** (rail 0, InfiniBand), **port 2 ↔ port 2** (rail 1, Ethernet). Connect with both machines powered off, then start storage-01 first.

### ▶ storage-01

```bash
[ "$(hostname)" = "storage-01" ] || echo "STOP: wrong node, run this on storage-01"
ibstat | grep -E 'Port 1|State|Physical|Rate|Link layer'     # port 1: Active, LinkUp, Rate 40, InfiniBand
sudo grep -E 'SUBNET UP|MASTER' /var/log/opensm-0x0002c90300000002.log | tail -3
sminfo                                                         # SMINFO_MASTER, priority 10
sudo ibnetdiscover | grep -i 'ca '                             # both HCAs
ping -c3 eagle-ib0 && ping -c3 eagle-ib1
ib_write_bw -d mlx4_0 -i 1                                     # server side; check the device name with: ibv_devices
```

### ▶ eagle

```bash
[ "$(hostname)" = "eagle" ] || echo "STOP: wrong node, run this on eagle"
ibstat | grep -E 'State|Rate'
ib_write_bw -d mlx4_0 -i 1 storage-01-ib0                      # client side: ~3-4 GB/s on QDR
sudo lspci -d 15b3: -vv | grep -E 'LnkCap|LnkSta'              # PCIe width of the HCA slot
```

**Expected:** port 1 `Active` at rate 40 (QDR), OpenSM `MASTER`, both rails answer ping, `ib_write_bw` about 3–4 GB/s (lower if eagle's chipset slot runs at x4).

Next steps after the bring-up (separate procedures): NFS over RDMA on rail 0 and the `nfs-rdma` StorageClass; Soft-RoCE v2 on rail 1; RDMA for pods (shared device plugin, Multus, IPoIB CNI).

---

# Change Log

| Revision | Date | Changes |
| :--- | :--- | :--- |
| 1.0 | 7 Dec 2026 | First version: complete rebuild procedure from bare metal (OS, networking, ConnectX-3, OpenSM, GPU driver, ZFS/NFS, Kubernetes, GPU in Kubernetes, CSI, Headlamp, kube-prometheus-stack, DCGM Exporter, Tailscale, Claude Code, acceptance checks, InfiniBand bring-up). Values as built on 7 December 2026. |
