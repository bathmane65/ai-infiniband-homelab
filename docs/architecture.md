---
title: "Home Lab — AI Compute, InfiniBand/RoCE Fabric & Kubernetes"
subtitle: "Architecture, Configuration, Operations and Certification Lab — A to Z"
author: "Athman Benhamena"
date: "Revision 1.6 — 7 December 2026"
---

# 1. Purpose of the Lab

This lab is a small, private AI and networking environment built at home on three machines. It serves three goals:

1. **Local AI workloads** on a consumer GPU node (`eagle`): LLM inference with Ollama, headless rendering, and 4-bit QLoRA fine-tuning.
2. **A two-node Kubernetes cluster** (`storage-01` + `eagle`) to practise GPU scheduling, storage integration and RDMA networking for pods.
3. **An InfiniBand / RDMA learning lab** on a direct-attached dual-rail fabric, used to prepare for the **NVIDIA-Certified Professional: AI Networking (NCP-AIN)** exam.

The design principle is simple: **every network has exactly one job**, every interface has a **stable name**, and every setting survives a reboot.

---

# 2. Lab at a Glance

| Item | Value |
| :--- | :--- |
| Machines | 3 (`eagle`, `storage-01`, `ubnvme`) |
| Kubernetes | v1.37.3, 2 nodes (`storage-01` control plane + worker, `eagle` GPU worker), Flannel, NFS StorageClass, Headlamp |
| Management network | 1GbE, Netgear 300 switch, `192.168.50.0/24`, no gateway |
| Internet | Wi-Fi on each machine, home router `192.168.1.0/24` (DHCP) |
| Data fabric | 2 × Mellanox ConnectX-3 VPI (`MCX354A-QCBT`), 2 × QSFP DAC, direct (no switch) |
| Rail 0 | InfiniBand QDR (40 Gb/s), IPoIB `10.10.10.0/24` |
| Rail 1 | Ethernet 10GbE, RoCE v1 (hardware) + Soft-RoCE v2, `10.10.20.0/24` |
| Monitoring | **kube-prometheus-stack** in Kubernetes on storage-01 (Prometheus Operator, Prometheus, Grafana, Alertmanager), **DCGM Exporter** on eagle; nodes, GPU, ZFS, NFS, InfiniBand counters, Kubernetes |
| Remote access | **Tailscale** tailnet on all three machines; subnet route `192.168.50.0/24` for Grafana, Headlamp and SSH from anywhere |
| OS | Ubuntu 26.04.1 LTS on all three machines |

---

# 3. Hardware Inventory

## 3.1 eagle — AI compute node / Kubernetes GPU worker

| Component | Detail |
| :--- | :--- |
| CPU | AMD Ryzen 5 9600X (6C/12T) |
| Motherboard | GIGABYTE B650 Eagle AX (AM5) |
| Memory | 32 GB Corsair Vengeance RGB RS DDR5-6000 — **upgrade to 64 GB planned January 2027** |
| Storage — OS | `nvme0n1` Kingston NV3 1 TB NVMe (`SNV3S1000G`): `/boot/efi` + `/` (ext4); also holds the Ollama models (~123 GB, `/usr/share/ollama/.ollama/models`) |
| Storage — backups | `nvme1n1` Kingston NV3 1 TB NVMe (`SNV3S1000G`): one ext4 partition mounted at `/data` (backups only: `backups/`, `Lexar_backup/`, `projects/`, `scripts/`; ~539 GB used) |
| GPU | MSI GeForce RTX 3060 Ventus 2X 12 GB OC (driver 595.112.07, CUDA 13.2) |
| 1GbE NIC | Realtek, MAC `02:00:00:00:50:11` → named `mgmt0` |
| Wi-Fi | `wlp7s0` |
| HCA | ConnectX-3 VPI `MCX354A-QCBT`, PCI `0000:05:00.0` (chipset slot) |
| OS / kernel | Ubuntu 26.04.1 LTS, Linux 7.0.0-44-generic |
| Power supply | Segotep GM850W (850 W) |
| Workloads | Ollama, OptiX Cycles render agent (`blender-agent.py`), QLoRA fine-tuning, custom GPU exporter (`:9835`), **DCGM Exporter** pod (Kubernetes) |
| Tailscale | `100.64.0.11` |

## 3.2 storage-01 — Storage server / Kubernetes control plane / Subnet Manager

| Component | Detail |
| :--- | :--- |
| CPU / RAM | 12 threads, 30 GiB RAM (no swap) |
| Storage — OS | `nvme0n1` Kingston NV3 1 TB NVMe (`SNV3S1000G`), 915 GiB root |
| Storage — data | `sda`, `sdb`: 2 × T-FORCE 1 TB SATA SSD, ZFS stripe `datapool` (~1.8 TB) — **2 identical SSDs planned**, to be attached as mirrors (RAID 10) |
| GPU | None |
| 1GbE NIC | MAC `02:00:00:00:50:12` → named `mgmt0` |
| Wi-Fi | `wlp6s0` |
| HCA | ConnectX-3 VPI `MCX354A-QCBT` (EC rev AA), PCI `0000:04:00.0`, PSID `MT_1090110018`, firmware 2.35.5100 |
| OS | Ubuntu 26.04.1 LTS |
| Power supply | Thermaltake Toughpower GT 850W |
| Roles | Kubernetes control plane (schedulable), OpenSM (rail 0, priority 10), ZFS + NFS server, Headlamp, **monitoring stack** (Prometheus, Grafana, Alertmanager, kube-state-metrics; all pods pinned here), Docker (firmware-tool container), Helm |
| Tailscale | `100.64.0.12` |

## 3.3 ubnvme — Portable management & monitoring station

| Component | Detail |
| :--- | :--- |
| Model | Lenovo V15 G4 ABP |
| CPU / RAM | AMD Ryzen 7 7730U (8C/16T), 40 GB DDR4 (36 GiB usable) |
| Storage | 1 TB WD Green SN350 NVMe + 1 TB Kingston SNV3S1000G in USB enclosure (`/mnt/extnvme`) |
| GPU | Integrated Radeon Vega 8 |
| Network | 1GbE `enp1s0` (management), Wi-Fi `wlp2s0` (Internet) |
| Roles | Node Exporter (Docker), Open WebUI, AnythingLLM, Codex CLI, **Claude Code** (`~/claude` on the ZFS pool), browser station for Grafana/Headlamp. **Not a Kubernetes node.** Prometheus and Grafana were moved off the laptop on 7 December 2026. |
| Tailscale | `100.64.0.20` |

## 3.4 Network hardware

| Item | Detail |
| :--- | :--- |
| Management switch | Netgear 300 unmanaged Gigabit switch |
| Data cables | 2 × 3 m QSFP passive copper DAC (`MC2206130-003`-compatible, QDR/40G) — **delivery 14 December 2026** |
| Cabling rule | HCA port 1 ↔ port 1 (rail 0), port 2 ↔ port 2 (rail 1) |

## 3.5 Adapter capabilities and limits (ConnectX-3 `MCX354A-QCBT`)

- **QDR / 10GbE SKU.** InfiniBand runs at QDR (40 Gb/s signalling, ~32 Gb/s usable, about 3–4 GB/s measured). Ethernet runs at 10GbE. FDR (56 Gb/s) and 40/56GbE need the `-FCBT` SKU.
- **RoCE v1 only** in hardware. RoCEv2 requires ConnectX-3 Pro or later; this lab uses **Soft-RoCE** (`rdma_rxe`) to practise RoCEv2.
- **End of life.** NVIDIA's MLNX_OFED dropped ConnectX-3 after the 4.9 LTS branch. The lab uses the inbox kernel drivers (`mlx4_core`, `mlx4_ib`, `mlx4_en`, `ib_ipoib`) and distribution `rdma-core`.
- **Firmware tools.** `mstflint`/`mstconfig` 4.33 shipped with Ubuntu 26.04 **crash (segmentation fault)** on ConnectX-3. Use version 4.21 from an Ubuntu 22.04 container (Section 6.5).
- **eagle PCIe slot.** The GPU occupies the CPU x16 slot; the HCA sits in a chipset slot that may be wired x4. At PCIe 3.0 x4 (~3.9 GB/s) both rails together roughly equal one QDR port. Check with `lspci -d 15b3: -vv | grep -E 'LnkCap|LnkSta'`.

---

# 4. Network Architecture

## 4.1 Network roles

| Network | Medium | Subnet | Job |
| :--- | :--- | :--- | :--- |
| Internet | Wi-Fi on each machine | `192.168.1.0/24` (DHCP) | Internet, package updates, image pulls. **The only default route on every machine.** |
| Management / Kubernetes | 1GbE copper, Netgear 300 | `192.168.50.0/24` | SSH, Grafana/Prometheus, Open WebUI → Ollama, Kubernetes API, node and pod traffic. **No gateway.** |
| Rail 0 (lab) | QSFP DAC, port 1 | `10.10.10.0/24` | InfiniBand: subnet manager, IPoIB, RDMA verbs, NFS over RDMA |
| Rail 1 (lab) | QSFP DAC, port 2 | `10.10.20.0/24` | Ethernet 10GbE: RoCE v1, Soft-RoCE v2, PFC / jumbo frames |
| Tailnet (overlay) | Tailscale over the Internet | `100.64.0.0/10` + subnet route `192.168.50.0/24` | Remote access to the management network (Grafana, Headlamp, SSH). No ports opened on the home router. |

## 4.2 Topology

```text
          Home router / Internet  192.168.1.0/24  (Wi-Fi)
     +-------------------+----------------------------+
  wlp2s0              wlp7s0                       wlp6s0
 +---+----+   +----------+----------+   +-------------+---------+
 | ubnvme |   |        eagle        |   |      storage-01       |
 |  .20   |   |         .11         |   |          .12          |
 +---+----+   +---+-------+------+--+   +---+-------+-------+---+
  enp1s0        mgmt0  ibp5s0  rail1      mgmt0  ibp4s0   rail1
     |            |       |      |          |       |       |
 ----+------------+-------|------|----------+--     |       |     Netgear 300 switch
                          |      |                  |       |     192.168.50.0/24 (mgmt/K8s)
                          +======|== rail 0 ========+       |     InfiniBand  10.10.10.0/24
                                 +======== rail 1 ==========+     Ethernet    10.10.20.0/24
```

## 4.3 Addressing and interface matrix

| Host | Interface | Bound by | Mode | Address | MTU | Purpose |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| eagle | `mgmt0` | MAC `02:00:00:00:50:11` | 1000BASE-T | `192.168.50.11/24` (static, no gateway) | 1500 | Management, Kubernetes node IP |
| eagle | `wlp7s0` | — | Wi-Fi | `192.168.1.86/24` (DHCP) | 1500 | Internet (default route) |
| eagle | `ibp5s0` | name | IPoIB connected | `10.10.10.1/24` | 65520 | Rail 0, InfiniBand |
| eagle | `rail1` | MAC `02:00:00:00:20:01` | Ethernet | `10.10.20.1/24` | 9000 | Rail 1, RoCE |
| storage-01 | `mgmt0` | MAC `02:00:00:00:50:12` | 1000BASE-T | `192.168.50.12/24` (static, no gateway) | 1500 | Management, Kubernetes API |
| storage-01 | `wlp6s0` | — | Wi-Fi | `192.168.1.87/24` (DHCP) | 1500 | Internet (default route) |
| storage-01 | `ibp4s0` | name | IPoIB connected | `10.10.10.2/24` | 65520 | Rail 0, InfiniBand, OpenSM |
| storage-01 | `rail1` | MAC `02:00:00:00:20:02` | Ethernet | `10.10.20.2/24` | 9000 | Rail 1, RoCE |
| ubnvme | `enp1s0` | — | 1000BASE-T | `192.168.50.20/24` | 1500 | Docked management |
| ubnvme | `wlp2s0` | — | Wi-Fi | `192.168.1.66/24` | 1500 | Internet |
| ubnvme | `docker0` / `br-compose` | — | bridges | `172.17.0.0/16`, `172.18.0.0/16` | 1500 | Container networks |

**Kubernetes ranges** (must not overlap): pod CIDR `10.244.0.0/16`, service CIDR `10.96.0.0/12`.

## 4.4 HCA identity

| Host | PCI | Port 1 (IB) | Port 1 GUID | Port 2 (ETH) | Port 2 MAC |
| :--- | :--- | :--- | :--- | :--- | :--- |
| eagle | `0000:05:00.0` | `ibp5s0` | `0x0002c90300000001` | `rail1` | `02:00:00:00:20:01` |
| storage-01 | `0000:04:00.0` | `ibp4s0` | `0x0002c90300000002` | `rail1` | `02:00:00:00:20:02` |

## 4.5 Name resolution (`/etc/hosts` on every machine)

```text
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
```

Keep Ubuntu's default `127.0.0.1` / `127.0.1.1` / `::1` lines at the top. No line may map a hostname to a `192.168.1.x` Wi-Fi address (Kubernetes would pick it up).

---

# 5. Design Decisions

| Decision | Reason |
| :--- | :--- |
| Wi-Fi holds the only default route | Internet stays separate from lab traffic; the management and data networks never become paths to the Internet. |
| Management network has no gateway (`never-default`) | Prevents the 1GbE switch from stealing the default route. |
| Port 1 = InfiniBand, port 2 = Ethernet | Lets InfiniBand and RoCE be practised at the same time, without switching modes. |
| Card firmware = VPI (auto-sense), driver pins the type | Firmware stays flexible (a port can be switched for an exercise); the driver option and a systemd service fix the type at every boot. |
| Interfaces named by MAC (`mgmt0`, `rail1`) | PCI bus numbers shift when hardware changes (the eagle 1GbE NIC moved from `enp5s0` to `enp6s0` after a reboot). MAC-based names never move. |
| Management connection bound to MAC, not name | Same reason; the address survives any rename. |
| NetworkManager only (`no-auto-default`, no installer netplan, networkd disabled on storage-01) | One configuration owner per machine; no duplicate or automatic connections. |
| Kubernetes on 1GbE, InfiniBand only as secondary pod network | Lab experiments on the fabric (stopping the SM, swapping cables, changing modes) must not take the cluster down; `ubnvme` cannot reach the fabric. |
| `ubnvme` not a Kubernetes node | A laptop that undocks would flap between Ready and NotReady. |
| Monitoring runs **in Kubernetes on storage-01** (kube-prometheus-stack), not on ubnvme | Monitoring must live on an always-on node, not on a laptop. The Prometheus Operator + ServiceMonitor model is how NVIDIA documents GPU and network monitoring (GPU Operator, Network Operator), so it is also exam practice. |
| Monitoring data on **local ZFS volumes** (`local-zfs` StorageClass, static PVs) instead of NFS | Prometheus TSDB on NFS is unsupported and risky (locking, fsync). Local PVs on `datapool/monitoring` keep the data on the pool with ZFS compression. |
| **DCGM Exporter** for GPU metrics | NVIDIA's official exporter (deployed by the GPU Operator); metrics are mapped to the pod using the GPU. The older custom exporter on `:9835` stays as a fallback. |
| **Tailscale** for remote access | WireGuard-based, no port forwarding, free for personal use; one subnet route exposes the management network to the owner's devices only. |
| ZFS stripe now, mirrors later | Lab data is not sensitive; full 1.8 TB now. Two identical SSDs will be attached to give RAID 10 without moving data. |
| Headlamp as the Kubernetes web UI | The classic Kubernetes Dashboard is archived; Headlamp is its official successor. |
| Claude Code on ubnvme, working in `~/claude` on the pool | ubnvme is the admin station (not a cluster node); everything the agent writes lands on storage-01's ZFS pool. |
| Hostname guard at the top of every command block | Commands ran on the wrong machine several times; the guard stops a block on the wrong node. |

---

# 6. Configuration Reference (as built)

## 6.1 HCA port types

**Firmware** (both cards): `LINK_TYPE_P1=VPI(3)`, `LINK_TYPE_P2=VPI(3)`. storage-01 was found locked to `ETH(2)` on both ports (left over from an earlier RoCE experiment) and was changed on 7 December 2026.

**Driver option** — `/etc/modprobe.d/mlx4.conf` (both machines), followed by `sudo update-initramfs -u`:

```text
options mlx4_core port_type_array=1,2
```

**Pinning service** — `/etc/systemd/system/mlx4-port-types.service` (eagle shown; storage-01 uses `0000:04:00.0`):

```ini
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
```

The loop waits up to 30 seconds for the driver to create its sysfs files (the first version failed on eagle because it ran too early).

**Verify:**

```bash
cat /sys/bus/pci/devices/<pci>/mlx4_port{1,2}          # ib / eth  (no "auto")
systemctl status mlx4-port-types.service --no-pager      # Finished, not Failed
```

## 6.2 Stable interface names

`/etc/systemd/network/10-mgmt0.link` and `10-rail1.link` on each machine (eagle values shown):

```ini
# 10-mgmt0.link
[Match]
MACAddress=02:00:00:00:50:11

[Link]
Name=mgmt0
```

```ini
# 10-rail1.link
[Match]
MACAddress=02:00:00:00:20:01

[Link]
Name=rail1
```

storage-01 uses `02:00:00:00:50:12` (mgmt0) and `02:00:00:00:20:02` (rail1). Run `sudo update-initramfs -u` after creating or changing `.link` files; the new name appears after the next reboot.

## 6.3 NetworkManager connections

Disable automatic "Wired connection N" profiles — `/etc/NetworkManager/conf.d/no-auto-default.conf`:

```ini
[main]
no-auto-default=*
```

Connections (eagle shown; storage-01 uses `.2` addresses, its own MAC and `ibp4s0`):

```bash
# Management - bound to MAC, highest priority, never the default route
sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address 02:00:00:00:50:11 \
  ipv4.method manual ipv4.addresses 192.168.50.11/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10

# Rail 0 - IPoIB connected mode
sudo nmcli con add type infiniband ifname ibp5s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.1/24 ipv4.never-default yes ipv6.method disabled

# Rail 1 - Ethernet, jumbo frames
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.1/24 ipv4.never-default yes ipv6.method disabled
```

Expected `nmcli con show`: Wi-Fi, `mgmt-lan`, `ib-rail0`, `rail1`, `lo` — nothing else.

Netplan: only `01-network-manager-all.yaml` and NetworkManager's own `90-NM-*.yaml` files remain in `/etc/netplan/`. The installer files were moved out:

| Host | Backup location |
| :--- | :--- |
| eagle | `/root/00-installer-config.yaml.bak` |
| storage-01 | `/root/netplan-backup/` (`00-installer-config.yaml`, `60-roce-lab.yaml`) |

storage-01 also has `systemd-networkd` disabled (`systemctl disable --now systemd-networkd.service systemd-networkd.socket`).

## 6.4 Subnet Manager (storage-01)

Only port 1 is InfiniBand, so one OpenSM instance runs, bound to rail 0's GUID at priority 10. `/etc/systemd/system/opensm@.service`:

```ini
[Unit]
Description=OpenSM for port GUID %i
After=network.target mlx4-port-types.service

[Service]
ExecStart=/usr/sbin/opensm -g %i -p 10 -f /var/log/opensm-%i.log
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl disable --now opensm
sudo systemctl enable --now opensm@0x0002c90300000002
```

Before the DAC is connected the log shows `SM port is down` — expected. Once linked, look for `SUBNET UP` / `Entering MASTER state`.

Optional exercise: a standby SM on eagle (`opensm@0x0002c90300000001` with `-p 5`) to practise SM election.

## 6.5 Firmware tool workaround (ConnectX-3 on Ubuntu 26.04)

```bash
# Query (replace 04:00.0 with 05:00.0 on eagle)
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && mstconfig -d 04:00.0 query"

# Change port types (example used on storage-01)
sudo docker run --rm -it --privileged -v /sys:/sys ubuntu:22.04 bash -c \
  "apt-get update -qq && apt-get install -y -qq mstflint >/dev/null && \
   mstconfig -y -d 04:00.0 set LINK_TYPE_P1=3 LINK_TYPE_P2=3"
# Reboot to apply
```

Docker (`docker.io`) is installed on storage-01 for this purpose.

---

# 7. Fabric Lab

## 7.1 Rail 0 — InfiniBand

| Check | Command | Expected |
| :--- | :--- | :--- |
| Port state | `ibstat` | Port 1: `State: Active`, `Physical state: LinkUp`, `Rate: 40`, `Link layer: InfiniBand` |
| Subnet manager | `sminfo` (storage-01) | `SMINFO_MASTER`, priority 10 |
| Peer | `ibnetdiscover` | Other host's port 1 GUID |
| IP | `ping eagle-ib0` / `ping storage-01-ib0` | Replies, MTU 65520 |
| Bandwidth | `ib_write_bw -d mlx4_0 -i 1` (server) / `... storage-01-ib0` (client) | ~3–4 GB/s (QDR), limited by eagle's PCIe slot width |
| Latency | `ib_write_lat -d mlx4_0 -i 1` | Low single-digit µs |

Note: the RDMA device name may differ from `mlx4_0` on Ubuntu 26.04 — check with `ibv_devices` or `rdma link`.

## 7.2 Rail 1 — Ethernet / RoCE

- **RoCE v1 (hardware):** test with `ib_write_bw -R` between `10.10.20.1` and `10.10.20.2`; check GIDs with `ibv_devinfo -v`.
- **RoCEv2 (Soft-RoCE):**

```bash
sudo modprobe rdma_rxe
sudo rdma link add rxe0 type rxe netdev rail1
ibv_devinfo -d rxe0 -v | grep -i gid        # RoCE v2 GIDs
ib_write_bw -d rxe0 -R                       # server
ib_write_bw -d rxe0 -R 10.10.20.1            # client
sudo tcpdump -i rail1 udp port 4791          # RoCEv2 packets on the wire
sudo rdma link delete rxe0                   # clean up
```

Before the DACs arrive, Soft-RoCE can be practised over the 1GbE network (`netdev mgmt0`).

- **Lossless Ethernet:** PFC on priority 3 on both NICs (`dcb pfc set dev rail1 prio-pfc 3:on`) or global pause (`ethtool -A rail1 rx on tx on`). ECN has no effect on a direct cable (no switch to mark packets).
- **Switching rail 1 to InfiniBand for an exercise:** `echo ib > /sys/bus/pci/devices/<pci>/mlx4_port2` on **both** hosts (then a second OpenSM instance is needed for port 2). The pinning service restores Ethernet at the next boot.

## 7.3 Fault drills (troubleshooting practice)

1. Stop OpenSM → ports drop to `Initializing`; diagnose with `ibstat`, `sminfo`.
2. Cross the cables (port 1 ↔ port 2) → mode mismatch, no link; diagnose with `ibnetdiscover`, `ip -br link`.
3. Set IPoIB to datagram mode on one side → MTU mismatch symptoms.
4. Pull a DAC during `ib_write_bw` → watch error counters with `perfquery`.
5. Run `ibdiagnet` before and after each drill.

---

# 8. Storage (storage-01)

## 8.1 ZFS pool `datapool` (as built)

| Item | Value |
| :--- | :--- |
| Layout | **Stripe** of 2 × T-FORCE 1 TB SATA SSD (no redundancy yet) |
| Disks | `ata-T-FORCE_1TB_SERIAL0000000000000A` (sda), `ata-T-FORCE_1TB_SERIAL0000000000000B` (sdb) |
| Usable | ~1.8 TB |
| Options | `ashift=12`, `autotrim=on`, `compression=zstd`, `atime=off`, `xattr=sa` |
| OS disk | `nvme0n1` (Kingston NV3 1 TB), separate from the pool |
| ZFS version | zfsutils-linux 2.4.1 |

```bash
sudo zpool create -o ashift=12 -o autotrim=on -O compression=zstd -O atime=off -O xattr=sa \
  datapool \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000A \
  /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000B
```

| Dataset | Mount | Purpose |
| :--- | :--- | :--- |
| `datapool/k8s` | `/datapool/k8s` | Kubernetes volumes (NFS, CSI) |
| `datapool/datasets` | `/datapool/datasets` | Training / AI datasets (NFS over RDMA later) |
| `datapool/backups` | `/datapool/backups` | Second copy of eagle `/data` backups |
| `datapool/claude` | `/datapool/claude` | Claude outputs and lab documents; mounted on ubnvme as `~/claude` |
| `datapool/monitoring` | `/datapool/monitoring` | Local PVs: `prometheus/` (50 Gi, owner `1000:2000`), `alertmanager/` (2 Gi, `1000:2000`), `grafana/` (5 Gi, `472:472`). Not exported. |

**Planned conversion to mirrors (RAID 10).** When two more identical T-FORCE 1 TB SSDs arrive, attach one to each existing disk. Each disk becomes a two-way mirror; the pool becomes `mirror-0` + `mirror-1` with ~1.8 TB usable, without moving data:

```bash
sudo zpool attach datapool /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000A /dev/disk/by-id/ata-<NEW-1>
sudo zpool attach datapool /dev/disk/by-id/ata-T-FORCE_1TB_SERIAL0000000000000B /dev/disk/by-id/ata-<NEW-2>
zpool status datapool     # resilvering, then mirror-0 and mirror-1 ONLINE
```

Until then, a single SSD failure loses the pool: eagle `/data` stays the primary copy of the backups. Snapshots protect against mistakes, not disk failure: `sudo zfs snapshot datapool/claude@$(date +%F)`.

Expected performance: reads ~1 GB/s, writes ~1 GB/s (stripe) — below one QDR rail (~3–4 GB/s).

## 8.2 NFS exports (as built)

`nfs-kernel-server` 2.8.5 on storage-01; `nfs-common` on eagle and ubnvme. `/etc/exports`:

```text
/datapool/k8s 192.168.50.0/24(rw,sync,no_subtree_check,no_root_squash) 10.10.10.0/24(rw,sync,no_subtree_check,no_root_squash)
/datapool/claude 192.168.50.0/24(rw,sync,no_subtree_check,root_squash)
```

ubnvme mounts the Claude share at boot (`/etc/fstab`; user `athman` has UID 1000 on both machines):

```text
192.168.50.12:/datapool/claude  /home/athman/claude  nfs  nfsvers=4.2,_netdev,nofail,x-systemd.automount  0 0
```

## 8.3 NFS over RDMA (rail 0, after the DACs)

```bash
# storage-01: /etc/nfs.conf  [nfsd]  rdma=y  rdma-port=20049
sudo systemctl restart nfs-server && cat /proc/fs/nfsd/portlist     # includes "rdma 20049"
# eagle
sudo mount -t nfs -o vers=4.2,proto=rdma,port=20049 storage-01-ib0:/datapool/datasets /mnt/datasets
nfsstat -m                                                           # proto=rdma
```

`/datapool/k8s` is already exported to `10.10.10.0/24`, ready for an `nfs-rdma` StorageClass.

## 8.4 Backups

| Location | Content | Protection |
| :--- | :--- | :--- |
| eagle `/data` (`nvme1n1p1`) | `backups/`, `Lexar_backup/`, `projects/`, `scripts/` | Single disk, same machine as the originals |
| storage-01 `datapool/backups` | Second copy of eagle `/data` (to be copied) | Other machine; stripe until the mirrors are added |

eagle `/etc/fstab`: `UUID=00000000-0000-0000-0000-000000000000  /data  ext4  defaults,noatime,nofail  0 2`

```bash
rsync -aH --info=progress2 /data/backups /data/Lexar_backup athman@storage-01:/datapool/backups/
```

Decision: the backup disk is **not** used for Ollama models or scratch data.

---

# 9. Kubernetes Cluster (as built, 7 December 2026)

## 9.1 Summary

| Item | Value |
| :--- | :--- |
| Version | Kubernetes **v1.37.3** (kubeadm, kubelet, kubectl held) |
| Runtime | containerd **2.2.2**, `SystemdCgroup = true` |
| Control plane | storage-01, `192.168.50.12:6443`, control-plane taint removed (runs pods) |
| Worker | eagle, `192.168.50.11`, labels `node-role.kubernetes.io/worker`, `gpu=rtx3060` |
| Node IPs | Pinned with `KUBELET_EXTRA_ARGS=--node-ip=…` in `/etc/default/kubelet` |
| CNI | Flannel, `--iface=mgmt0`, pod CIDR `10.244.0.0/16` |
| Services | CIDR `10.96.0.0/12`, DNS `10.96.0.10` (CoreDNS) |
| NodePorts | Limited to `192.168.50.0/24` (`nodePortAddresses` in kube-proxy) |
| Package manager | Helm 3.22.2 on storage-01 |
| Client | `kubectl` on storage-01 (`~/.kube/config`); ubnvme (to confirm) |

Verified: both nodes Ready with management IPs; pod-to-pod ping across nodes (0% loss, ~0.6 ms); `kubernetes.default.svc.cluster.local` → `10.96.0.1`; external names resolve.

## 9.2 Installation reference

Both nodes:

```bash
sudo swapoff -a && sudo sed -i '/\sswap\s/ s/^/#/' /etc/fstab
printf 'overlay\nbr_netfilter\n' | sudo tee /etc/modules-load.d/k8s.conf
printf 'net.bridge.bridge-nf-call-iptables=1\nnet.bridge.bridge-nf-call-ip6tables=1\nnet.ipv4.ip_forward=1\n' | sudo tee /etc/sysctl.d/99-k8s.conf
sudo sysctl --system
sudo apt install -y containerd
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt update && sudo apt install -y -o Dpkg::Options::="--force-confold" kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
echo 'KUBELET_EXTRA_ARGS=--node-ip=192.168.50.1X' | sudo tee /etc/default/kubelet   # .11 eagle, .12 storage-01
```

`--force-confold` keeps `/etc/default/kubelet`; answering `Y` to the package prompt replaces it with an empty file.

storage-01:

```bash
sudo kubeadm init --apiserver-advertise-address=192.168.50.12 --pod-network-cidr=10.244.0.0/16
kubectl taint nodes storage-01 node-role.kubernetes.io/control-plane-
curl -sLO https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
sed -i 's/- --kube-subnet-mgr/- --kube-subnet-mgr\n        - --iface=mgmt0/' kube-flannel.yml
kubectl apply -f kube-flannel.yml
kubectl -n kube-system get cm kube-proxy -o yaml \
  | sed 's/nodePortAddresses: null/nodePortAddresses: ["192.168.50.0\/24"]/' | kubectl apply -f -
kubectl -n kube-system rollout restart ds kube-proxy
kubectl label node eagle node-role.kubernetes.io/worker= gpu=rtx3060
```

eagle joins with the `kubeadm join` line (new token: `kubeadm token create --print-join-command` on storage-01).

## 9.3 GPU (eagle)

| Item | Value |
| :--- | :--- |
| NVIDIA Container Toolkit | 1.20.2 (`nvidia-ctk runtime configure --runtime=containerd --set-as-default`) |
| Runtime config | Drop-in `/etc/containerd/conf.d/99-nvidia.toml`; main `config.toml` unchanged |
| CDI | `nvidia-cdi-refresh` service regenerates the GPU description after driver updates |
| Device plugin | v0.20.2, DaemonSet restricted to `nodeSelector: gpu=rtx3060` |
| Capacity | `nvidia.com/gpu: 1` |
| Verified | Pod running `nvidia-smi` sees the RTX 3060 (driver 595.112.07, CUDA 13.2) |

```bash
kubectl -n kube-system patch ds nvidia-device-plugin-daemonset --type merge \
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"gpu":"rtx3060"}}}}}'
```

Ollama runs on eagle **outside** Kubernetes; the scheduler cannot see the VRAM it uses. Stop Ollama or unload models (`ollama stop <model>`) before GPU pods, or keep jobs small enough to share 12 GB.

## 9.4 Storage (CSI)

`csi-driver-nfs` (Helm, namespace `kube-system`) and a default StorageClass:

```yaml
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
```

Verified with a 1 Gi ReadWriteMany claim: Bound; a pod on eagle wrote a file that appeared under `/datapool/k8s` on storage-01; deleting the claim removed its folder. Folders outside `/datapool/k8s` are never touched by Kubernetes.

## 9.5 Headlamp (web UI)

| Item | Value |
| :--- | :--- |
| Install | Helm chart `headlamp/headlamp`, namespace `kube-system`, `service.type=NodePort` |
| URL | `http://192.168.50.12:32554` (management network only) |
| Login | Token of service account `kube-system/headlamp` (bound to `cluster-admin` by binding `headlamp-admin`) |
| Token | `~/headlamp-token.txt` on storage-01 (mode 600), valid 30 days |

```bash
kubectl -n kube-system create token headlamp --duration=720h > ~/headlamp-token.txt    # renew
```

Tokens are passwords: never paste them in chats or notes. Tokens of a service account are cancelled by recreating the account (`kubectl -n kube-system delete sa headlamp` then `helm upgrade headlamp headlamp/headlamp -n kube-system --reuse-values`).

Health check: the event list is history (kept 1 hour). Current state: `kubectl get pods -A | grep -v Running` → only the header line.

## 9.6 Next phases

1. `nfs-rdma` StorageClass on rail 0 after the DACs.
2. RDMA for pods: RDMA shared device plugin (vendor `15b3`, device `1003`), Multus, IPoIB CNI, `ib_write_bw` between pods.
3. Optional: ubnvme as a tainted third node (`lab=laptop:NoSchedule`).

---

# 10. Monitoring, Remote Access and Admin Tools

Since 7 December 2026 monitoring runs **inside Kubernetes** with **kube-prometheus-stack** (Helm release `kps`, namespace `monitoring`). Every pod of the stack is pinned to storage-01, the always-on node. The old Docker Compose Prometheus and Grafana on ubnvme were removed; only ubnvme's node exporter remains.

## 10.1 Architecture

```text
 eagle (GPU worker)                          storage-01 (control plane, always on)
 +---------------------------+               +--------------------------------------------+
 | node-exporter :9100 (host)|<---scrape-----| Prometheus  (NodePort 30090, 90 d, 50 Gi)  |
 | GPU exporter  :9835 (host)|<---scrape-----|   - ServiceMonitors (operator-managed)     |
 | DCGM Exporter pod :9400   |<---scrape-----|   - additionalScrapeConfigs (host targets) |
 | kubelet/cAdvisor :10250   |<---scrape-----| Alertmanager (NodePort 30903, 2 Gi)        |
 +---------------------------+               | Grafana      (NodePort 30300, 5 Gi)        |
 ubnvme (laptop, optional)                   | Prometheus Operator, kube-state-metrics    |
 | node-exporter :9100 (Docker)|<--scrape----| node-exporter :9100 (host)                 |
                                             +--------------------------------------------+
                                               volumes: local-zfs PVs on /datapool/monitoring
```

## 10.2 Components (as built)

| Component | Version / setting |
| :--- | :--- |
| Helm chart | `prometheus-community/kube-prometheus-stack`, release `kps`, namespace `monitoring`, values `~/kps-values.yaml` (storage-01) |
| Prometheus | v3.16.0, NodePort **30090**, retention **90 d**, 50 Gi local PV, all `*SelectorNilUsesHelmValues: false` (selects every ServiceMonitor/PodMonitor/rule in the cluster) |
| Prometheus Operator / config reloader | v0.95.2 |
| Alertmanager | v0.35.1, NodePort **30903**, 2 Gi local PV (no receivers yet) |
| Grafana | 13.3.2, NodePort **30300**, 5 Gi local PV, admin credentials from secret `monitoring/grafana-admin` |
| kube-state-metrics | Chart sub-component (`kps-kube-state-metrics`). The standalone release in `kube-system` was uninstalled. |
| Disabled chart parts | `nodeExporter` (hosts run their own), `kubeControllerManager`, `kubeScheduler`, `kubeEtcd`, `kubeProxy` (kubeadm binds them to localhost) |
| Storage | StorageClass `local-zfs` (`kubernetes.io/no-provisioner`, `WaitForFirstConsumer`), PVs `monitoring-prometheus` 50 Gi, `monitoring-alertmanager` 2 Gi, `monitoring-grafana` 5 Gi, `Retain`, node affinity storage-01; manifest `~/monitoring-pv.yaml` |
| DCGM Exporter | Chart `gpu-helm-charts/dcgm-exporter` 4.10.0, namespace `monitoring`, `nodeSelector gpu=rtx3060`, ServiceMonitor interval **30 s** (scrape timeout 25 s); values `~/dcgm-values.yaml` |

URLs (management network or tailnet): Grafana `http://192.168.50.12:30300`, Prometheus `http://192.168.50.12:30090`, Alertmanager `http://192.168.50.12:30903`.

## 10.3 Scrape targets (20 of 20 UP, 7 December 2026, plus DCGM)

| Source | Targets | Provides |
| :--- | :--- | :--- |
| ServiceMonitors (chart) | API server, kubelet + cAdvisor + probes (both nodes), CoreDNS, kube-state-metrics, operator, Prometheus, Alertmanager, Grafana | Kubernetes control plane, pods, containers, PVCs |
| ServiceMonitor `dcgm-exporter` | DCGM pod on eagle, `:9400` | GPU metrics with pod attribution (`exported_pod`, `exported_namespace`) |
| `additionalScrapeConfigs` job `node_exporter` | `192.168.50.11:9100`, `192.168.50.12:9100`, `192.168.50.20:9100` | Hosts; on storage-01 also ZFS, NFS server, InfiniBand counters, systemd. ubnvme is DOWN while undocked (expected). |
| `additionalScrapeConfigs` job `nvidia_gpu` | `192.168.50.11:9835` (label `nodename=eagle`) | Custom GPU exporter (fallback) |

**DCGM metrics available on the RTX 3060** (15): `DCGM_FI_DEV_GPU_TEMP_CELSIUS`, `_BOARD_POWER_WATTS`, `_GPU_ENERGY_JOULES_TOTAL`, `_GPU_UTIL_RATIO`, `_MEMORY_UTIL_RATIO`, `_ENC_UTIL_RATIO`, `_DEC_UTIL_RATIO`, `_FB_USED/FREE/RESERVED/CAPACITY_BYTES`, `_SM_CLOCK_HERTZ`, `_MEMORY_CLOCK_HERTZ`, `_PCIE_REPLAY_TOTAL`, `_VGPU_LICENSE_STATUS`. Profiling metrics (`DCGM_FI_PROF_*`: tensor, DRAM, PCIe bandwidth) are **not supported on GeForce** and are skipped. This exporter release uses unit-suffixed names (`…_CELSIUS`, `…_RATIO`); dashboards written for the old names (e.g. Grafana ID 12239) show no data.

## 10.4 Grafana dashboards

| Dashboard | UID | Source |
| :--- | :--- | :--- |
| Kubernetes / Compute Resources / … (cluster, nodes, namespaces, pods, workloads, PVs) | chart | Installed by the chart (sidecar) |
| Node Exporter Full | from ID **1860** | Grafana.com; Job `node_exporter`, Host = node `IP:9100` |
| Eagle - RTX 3060 GPU Telemetry | `eagle-rtx3060-gpu` | Exported from the old Grafana; data source UID changed `old-datasource-uid` → `prometheus` |
| DCGM - MAX By GPU (eagle RTX 3060) | `dcgm-eagle` | Custom (`dcgm-gpu-eagle.json`); 11 panels; queries wrapped in `max by (gpu)` so the series with and without pod labels merge; "Pods using the GPU" table |

Load test (CUDA `nbody` pod with `nvidia.com/gpu: 1`, 7 December 2026): GPU 100 %, ~72 °C peak, ~170 W (RTX 3060 power limit), SM ~1.9 GHz, PCIe replays 0.

ZFS panels (unchanged): pool health `node_zfs_zpool_state{zpool="datapool", state="online"}`; alert expression `sum(node_zfs_zpool_state{zpool="datapool", state!="online"}) > 0`.

## 10.5 Other services on ubnvme

| Service | Port | Notes |
| :--- | :--- | :--- |
| Open WebUI | 3000 (internal 8080) | Uses Ollama on eagle `:11434` |
| AnythingLLM | 3001 | RAG indexing |
| Node Exporter | 9100 | Only remaining service of `~/monitoring-stack/` (Prometheus and Grafana containers removed; volumes kept). Do not run `docker compose up -d` there until the two services are deleted from `docker-compose.yml`. |

## 10.6 Remote access (Tailscale)

| Item | Value |
| :--- | :--- |
| Account | Tailscale personal plan |
| Machines | eagle `100.64.0.11`, storage-01 `100.64.0.12`, ubnvme `100.64.0.20` |
| Subnet route | `192.168.50.0/24` advertised from the lab and approved in the admin console |
| Key expiry | Disabled for the lab nodes |
| MagicDNS | On (`storage-01`, `eagle`, `ubnvme` resolve on the tailnet) |

Remote checks: Grafana dashboards, Headlamp, `ssh athman@storage-01`, `kubectl get nodes`.

## 10.7 Claude Code (agent on ubnvme)

| Item | Value |
| :--- | :--- |
| Install | `curl -fsSL https://claude.ai/install.sh \| bash` (native, auto-updating; v2.1.337 on 7 December 2026) |
| Account | Claude Pro subscription |
| Working folder | `~/claude` = NFS mount of `storage-01:/datapool/claude` |
| Context | `~/claude/CLAUDE.md` = copy of this document (replace after each revision) |
| Mode | Ask before commands and edits (auto mode off) |

Use: `cd ~/claude && claude` for interactive work; `claude -p "…"` for scripted tasks (cron). Cloud scheduled tasks cannot reach the lab network. If `claude` exits immediately after an update, start it again; `claude doctor` checks the installation.

---

# 11. Security

- **SSH (target state):** key-based only (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin prohibit-password`). Trust flows from ubnvme to the nodes; the ubnvme key is passphrase-protected (the laptop is portable).
- **Firewall (open item, deferred by the owner until the build is complete):** `ufw` default deny incoming on the Wi-Fi interfaces (`wlp7s0`, `wlp6s0`, `wlp2s0`); allow `mgmt0`, `ibp*`, `rail1`, `tailscale0`, the pod CIDR `10.244.0.0/16` and the service CIDR; `ufw default allow routed` (Kubernetes forwards traffic).
- **Wi-Fi exposure:** all machines are on the home Wi-Fi with public IPv6 addresses. Services must listen on the management address only. Audit with `sudo ss -tulnp | grep -vE '127\.0\.0|192\.168\.50|10\.10\.|100\.'`.
- **Remote access:** only through Tailscale (WireGuard). Nothing is port-forwarded on the home router. Tailnet access is limited to the owner's account; review devices in the admin console regularly.
- **Docker bypasses ufw:** on ubnvme, bind published ports to `192.168.50.20` in Compose and add `iptables -I DOCKER-USER -i wlp2s0 -j DROP`.
- **Ollama** has no authentication: set `OLLAMA_HOST=192.168.50.11:11434`.
- **Fabric isolation:** rails have no gateway and are not advertised (not in the Tailscale subnet route). Kubernetes requires `net.ipv4.ip_forward=1`, so isolation relies on addressing and firewalling.
- **Kubernetes:** the API server (`192.168.50.12:6443`) and all NodePorts (Headlamp 32554, Grafana 30300, Prometheus 30090, Alertmanager 30903) are bound to the management network only (`nodePortAddresses`). Prometheus and Alertmanager have no login: reachable only from the management network and the tailnet.
- **Tokens and secrets:** Headlamp token (30 days, `~/headlamp-token.txt` on storage-01, mode 600). Grafana admin password in secret `monitoring/grafana-admin` (typed with `read -s`, never on the command line). The old `prometheus-external` service account and its 1-year token were **deleted** on 7 December 2026 (token file removed from ubnvme). Never paste tokens or passwords in chats or notes; cancel a leaked token by recreating its service account.
- **NFS:** `/datapool/k8s` uses `no_root_squash` (needed by the CSI driver); `/datapool/claude` uses `root_squash`. Both are exported to lab subnets only. `/datapool/monitoring` is not exported.

---

# 12. Operations

## 12.1 Power-on / power-off order

| Action | Order | Why |
| :--- | :--- | :--- |
| Power on | storage-01 → wait ~2 min → eagle → dock ubnvme | storage-01 runs the control plane, the SM and NFS |
| Power off | eagle → storage-01 | Reverse order; no `kubectl drain` needed for a full lab shutdown |
| Single-node maintenance | `kubectl drain eagle --ignore-daemonsets --delete-emptydir-data` → work → `kubectl uncordon eagle` | Used for the January RAM upgrade |

If a reboot is blocked by the desktop session ("Operation inhibited"), use `sudo systemctl reboot -i`.

## 12.2 Health check after each start

```bash
ip -br addr | grep -E 'mgmt0|rail1|ibp'                  # names and addresses present
ip route | grep default                                    # only via Wi-Fi
cat /sys/bus/pci/devices/<pci>/mlx4_port{1,2}              # ib / eth
ibstat | grep -E 'State|Rate'                              # port 1 Active, 40 (cables connected)
kubectl get nodes                                          # both Ready
kubectl get pods -A | grep -v Running                      # only the header line
zpool status -x                                            # "all pools are healthy" (storage-01)
mount | grep datapool/claude                               # ~/claude mounted (ubnvme)
```

Monitoring check (storage-01):

```bash
kubectl -n monitoring get pods                                                  # all Running, all containers ready
curl -s http://192.168.50.12:30090/api/v1/targets | grep -o '"health":"[a-z]*"' | sort | uniq -c   # all "up" (ubnvme down if undocked)
```

## 12.3 Power and running cost

| Machine | PSU | Typical draw (estimate) |
| :--- | :--- | :--- |
| eagle | Segotep GM850W | ~60–80 W idle, ~300 W under full GPU load (RTX 3060 limit 170 W measured by DCGM) |
| storage-01 | Thermaltake Toughpower GT 850W | ~40–60 W (no GPU, 2 SATA SSDs) |
| ubnvme | Laptop charger | ~10–25 W when docked |

Running cost at a residential rate of about **$0.115 per kWh**: Both nodes idle 24 h/day (≈ 120 W) ≈ 88 kWh/month ≈ **$10/month**. Measure with a plug-in power meter to replace these estimates. An 850 W PSU only supplies what the machine draws; the size does not raise the bill.

## 12.4 Periodic tasks

| Task | When |
| :--- | :--- |
| `sudo kubeadm certs check-expiration` (renew with `kubeadm certs renew all`); copy the new `admin.conf` to `~/.kube/config` | Before 7 December 2027 |
| Renew the Headlamp token (`kubectl -n kube-system create token headlamp --duration=720h`) | Every 30 days (next: ~6 January 2027) |
| `zfs snapshot datapool/claude@<date>` before big changes | As needed |
| Replace `~/claude/CLAUDE.md` with the latest lab document | After each revision |
| `zpool scrub datapool` | Monthly |
| `helm repo update` and review chart upgrades (`kps`, `dcgm-exporter`, `headlamp`, `csi-driver-nfs`); read release notes first | Quarterly |
| Check Prometheus volume use (`df -h /datapool/monitoring/prometheus`); 50 Gi holds 90 days at the current target count | Monthly |
| Memory test after RAM upgrade (MemTest86 / `memtester`) | January 2027 |
| Re-check interface names after any hardware change | Every hardware change |

---

# 13. Troubleshooting Log (7 December 2026)

| # | Symptom | Cause | Fix |
| :--- | :--- | :--- | :--- |
| 1 | eagle IB ports appeared as `eth0`/`eth1` after a cold boot | Firmware VPI auto-sense with no cable → defaults to Ethernet | `port_type_array=1,2` + pinning service |
| 2 | `mstconfig` / `mstflint` segmentation fault on both machines | Bug in mstflint 4.33 (Ubuntu 26.04) with ConnectX-3 | Run mstflint 4.21 in an Ubuntu 22.04 container |
| 3 | storage-01: `Requested port type for port 1 is not supported on this HCA` | Firmware locked to `LINK_TYPE ETH(2)` on both ports | `mstconfig set LINK_TYPE_P1=3 LINK_TYPE_P2=3` (container) + reboot |
| 4 | eagle lost `192.168.50.11` after reboot | 1GbE NIC renamed `enp5s0` → `enp6s0`; `mgmt-lan` bound to the old name; NetworkManager auto-created "Wired connection 1" | Bind `mgmt-lan` to MAC, `no-auto-default=*`, `.link` file → `mgmt0` |
| 5 | Old `roce-rail1` / `roce-rail2` connections with no interface binding | Leftovers from an earlier experiment; could attach to any port | Deleted |
| 6 | Installer netplan profile (`link-local`) competing with `mgmt-lan` | `00-installer-config.yaml` | Moved to backup, `netplan generate` |
| 7 | storage-01: `192.168.50.12` on both `mgmt0` and `rail1` | Stale `netplan-enp5s0` profile attached to `rail1` | Deleted profile, `ip addr flush dev rail1`, disabled `systemd-networkd` |
| 8 | Pinning service failed on eagle at boot (`status=2`) | Ran before `mlx4_core` created the sysfs files | Wait loop (up to 30 s) in `ExecStart` |
| 9 | `ping eagle` failed on storage-01 | No cluster entries in `/etc/hosts` | Added the hosts block |
| 10 | Kubernetes packages installed on storage-01 replaced `/etc/default/kubelet` | `Y` answered at the package configuration prompt | Rewrote the `--node-ip` line; later installs use `--force-confold` |
| 11 | storage-01 got eagle's node IP | Both `--node-ip` lines ran on storage-01 | Rewrote with `.12`; commands now start with a hostname guard |
| 12 | `nslookup kubernetes.default` → NXDOMAIN in a busybox pod | busybox `nslookup` ignores search domains | Full name `kubernetes.default.svc.cluster.local` resolves; DNS is fine |
| 13 | `nvidia-device-plugin` CrashLoop/BackOff on storage-01 | DaemonSet ran on every node; storage-01 has no GPU | `nodeSelector: gpu=rtx3060` |
| 14 | Headlamp token had no rights | The chart already owned a binding named `headlamp-admin` for its own account | Use the chart's `headlamp` account; deleted the extra account |
| 15 | Admin tokens pasted into a chat | Token printed to the terminal | Recreated the `headlamp` service account (cancels all its tokens); tokens now written to files |
| 16 | Headlamp warnings after every fix | The event list keeps one hour of history | Check current state with `kubectl get pods -A \| grep -v Running` |
| 17 | storage-01 node exporter returned 0 ZFS/NFS metrics | `curl` ran right after the restart | Re-checked: 435 ZFS, 90 NFS server, 49 InfiniBand metrics |
| 18 | `http://ubnvme:3002` failed from storage-01 (`000`) | `ubnvme` missing from storage-01's `/etc/hosts` | Works by IP (`200`); add the hosts block on storage-01 |
| 19 | `claude` exited immediately | First launch right after an automatic update | Start again; `claude doctor` found no issue |
| 20 | `kubectl … describe pod <pod-name>` failed | Placeholder typed literally (`<` `>` are shell redirections) | Commands now use exact names or label selectors (`-l app.kubernetes.io/name=…`) |
| 21 | Grafana sidecar log: `OSError: [Errno 98] Address in use` | Both k8s-sidecar containers try to open the same health port in the shared pod network | Harmless: the sidecar still reloads dashboards/datasources (`200 OK`); pod `3/3` |
| 22 | Imported dashboard: red triangles, "No data" | Panels referenced the old Grafana's data source UID `old-datasource-uid` | Replaced with the new data source UID `prometheus` in the JSON model |
| 23 | `curl …/query?query=up{job="nvidia_gpu"}` → `parse error: unexpected "="` | curl treats `{ }` in a URL as a glob pattern | `curl -G … --data-urlencode 'query=…'` |
| 24 | DCGM pod Running but no data in Prometheus; no `dcgm` scrape pool | ServiceMonitor `interval: 15s` with chart default `scrapeTimeout: 25s`; the operator **silently skips** a ServiceMonitor whose timeout exceeds its interval | Interval 30 s (chart default) in `~/dcgm-values.yaml`, `helm upgrade` |
| 25 | Query `DCGM_FI_DEV_GPU_TEMP` empty | DCGM Exporter 4.x uses unit-suffixed names | `DCGM_FI_DEV_GPU_TEMP_CELSIUS`; list names with `count by (__name__) ({__name__=~"DCGM_.*"})` |
| 26 | Every DCGM panel showed two "GPU 0" values during a GPU job | While a pod holds the GPU, DCGM adds `exported_pod`/`exported_namespace` labels, creating a second series | Queries wrapped in `max by (gpu) (…)` |
| 27 | `gpu-burn: command not found` | `gpu-burn` was the test pod's name, not a program | Run the `kubectl run gpu-burn …` command (CUDA `nbody` sample) |

---

# 14. NCP-AIN Certification Plan

## 14.1 Exam domains and lab coverage

Weights from NVIDIA's NCP-AIN study guide. Coverage figures are the lab owner's working estimates.

| Domain | Weight | Where it is practised |
| :--- | :---: | :--- |
| NVIDIA InfiniBand Networking | 30% | **This lab, rail 0:** SM election and priority, LIDs/GUIDs, PKeys, IPoIB modes, MTU, link negotiation |
| NVIDIA Spectrum Networking | 30% | **NVIDIA DSX Air** (Cumulus Linux, NVUE, BGP/EVPN, RoCE QoS); rail 1 for host-side RoCE |
| Troubleshooting Tools | 20% | **This lab:** `ibstat`, `ibnetdiscover`, `iblinkinfo`, `perfquery`, `ibdiagnet`, `perftest`, fault drills |
| Automation & Configuration | 10% | Ansible from ubnvme against the lab and Air; NVUE in Air |
| Kubernetes Integration | 5% | **This lab:** RDMA shared device plugin, Multus, IPoIB CNI, SR-IOV concepts |
| AI Data Center Design | 5% | Documentation; BlueField course |

Estimated hands-on coverage with the current hardware plus Air: about **60%** of the exam weight. Not available on this hardware: UFM, SHARP, adaptive routing, BlueField hardware, Spectrum-X, hardware RoCEv2.

## 14.2 Training

- **NVIDIA Academy — BlueField DPU fundamentals** (self-paced, ~4 h): DPU architecture, DOCA install, RShim/BMC, BFB images, NIC vs DPU mode, link types, SR-IOV, representors, BlueMan. Covers the BlueField gap.
- Further Academy courses worth taking if available: InfiniBand Network Administration, Cumulus Linux, Spectrum-X, UFM.
- Course lab environments are available only for a limited time — complete labs during the course window and keep command logs to repeat them here.

## 14.3 Possible future hardware

| Option | Gain | Notes |
| :--- | :--- | :--- |
| 2 × ConnectX-4 Lx (`MCX4121A-ACAT`, 25GbE SFP28) + SFP28 DAC | +7–8 points hands-on; hardware RoCEv2; switchdev/representors; current DOCA support | Ethernet only; needs a free PCIe slot in eagle (tight); 25G FEC must match on both ends |
| 2 × ConnectX-5 VPI (`MCX556A-ECAT`) + QSFP28 DACs | InfiniBand (EDR) **and** hardware RoCEv2 in one slot; current DOCA | Replaces the ConnectX-3 cards |
| MikroTik CRS510-8XS-2XQ | Real ECN marking / PFC end-to-end with 25G cards | Not NVIDIA syntax |
| Used NVIDIA SN2010 (Cumulus SKU, part number ending in C) | Real Spectrum + Cumulus hardware | Expensive, noisy |
| ConnectX-6 Lx `MCX631102AN-ADAT` (25GbE, PCIe 4.0 x8), ~$430 each | Newer ASIC; nothing exam-relevant over a ConnectX-4 Lx | Evaluated 7 December 2026 and **rejected**: Ethernet only, two cards needed (~$860), GPUDirect RDMA impossible with a GeForce GPU anyway |

Current decision (confirmed 7 December 2026): keep the ConnectX-3 cards and use NVIDIA Air for the Spectrum side. If hardware RoCEv2 is wanted later, a used ConnectX-4 Lx pair with a DAC (~$120) is the value option; check for a free x8 slot first.

---

# 15. Open Items

| Item | When |
| :--- | :--- |
| Connect DACs; verify rail 0 `Active` / `Rate 40`, OpenSM MASTER, ping both rails | 14 December 2026 |
| First `ib_write_bw` / `ib_write_lat` baseline; check eagle `LnkSta` width | 14 December 2026 |
| `nfs-rdma` StorageClass and NFS over RDMA mount on rail 0 | After the DACs |
| Alertmanager receiver to the phone (ntfy / Telegram / email) and rules: node down, pool degraded, disk > 85 %, GPU > 80 °C, CrashLoopBackOff | Deferred by the owner |
| Firewall (`ufw`) on all three machines; SSH hardening review | Planned |
| BIOS "Restore on AC Power Loss → On"; unattended security updates without reboot | Planned |
| Record which node advertises the Tailscale subnet route (`tailscale status` / admin console) | Next session |
| Remove the `prometheus` and `grafana` services from ubnvme `~/monitoring-stack/docker-compose.yml`; delete their volumes when no longer needed | Next session |
| Confirm eagle firmware `LINK_TYPE` = VPI with the container query | Next session |
| Confirm `kubectl` on ubnvme (`kubectl get nodes`) | Next session |
| Copy eagle `/data` backups to `datapool/backups` | Any time |
| Soft-RoCE (RoCEv2) over 1GbE; first NVIDIA Air topology; BlueField course | Phase 1 of the study plan |
| Buy 2 identical T-FORCE 1 TB SSDs; `zpool attach` to make mirrors (RAID 10) | In a few weeks |
| eagle RAM 32 → 64 GB (prefer 2 × 32 GB); memory test; drain/uncordon | January 2027 |

Closed in rev 1.6: `/etc/hosts` block on storage-01; Grafana Kubernetes dashboards (now installed by the chart); monitoring off the laptop; GPU metrics with DCGM.

---

# 16. Change Log

| Revision | Date | Changes |
| :--- | :--- | :--- |
| 1.0 | — | Initial architecture document |
| 1.1 | 4 Dec 2026 | Corrected adapter speeds (QDR/10GbE) and RoCE version (v1); two DACs; one SM per port; security fixes |
| 1.2 | 4 Dec 2026 | Network roles (Wi-Fi Internet, 1GbE mgmt/K8s, IB lab); Kubernetes design; ZFS plan; NCP-AIN plan |
| 1.3 | 7 Dec 2026 | Port 1 InfiniBand / port 2 Ethernet split; MAC-based names `mgmt0`/`rail1`; NetworkManager clean-up; storage-01 firmware changed ETH → VPI via container mstflint; OpenSM on rail 0; Kubernetes procedure with `--iface=mgmt0`; monitoring stays on ubnvme; operations and power order; troubleshooting log; training and hardware options |
| 1.4 | 7 Dec 2026 | Disk inventory: eagle has two NVMe drives (OS + Ollama models; second drive = backups only at `/data`, mounted by UUID with `nofail`); storage-01 OS on NVMe, data on 2 × T-FORCE 1 TB SATA SSD; ZFS `autotrim=on`, `datapool/backups`; new section 8.3 Backups |
| 1.5 | 7 Dec 2026 | As-built Kubernetes v1.37.3 (kubeadm, containerd 2.2.2, Flannel on `mgmt0`, NodePorts on mgmt only); GPU via NVIDIA Container Toolkit 1.20.2 and device plugin v0.20.2 (eagle only); ZFS `datapool` built as a stripe with planned conversion to mirrors; datasets `k8s`, `datasets`, `backups`, `claude`; NFS exports and `csi-driver-nfs` default StorageClass; Headlamp web UI; storage-01 node exporter (ZFS, NFS, InfiniBand); kube-state-metrics and kubelet/cAdvisor in Prometheus; Claude Code on ubnvme with `~/claude` on the pool; storage-01 CPU/RAM recorded; security, operations, troubleshooting (items 10–19) and open items updated |
| 1.6 | 7 Dec 2026 | Monitoring moved into Kubernetes: kube-prometheus-stack (Prometheus 3.16, Grafana 13.3, Alertmanager 0.35, operator 0.95) pinned to storage-01 with local ZFS volumes (`datapool/monitoring`, StorageClass `local-zfs`), host exporters via `additionalScrapeConfigs`; DCGM Exporter 4.10 on eagle with ServiceMonitor; dashboards 1860, GPU telemetry, DCGM; old laptop stack, standalone kube-state-metrics and `prometheus-external` account removed; Tailscale remote access (subnet route `192.168.50.0/24`); PSUs and running cost; security section updated; troubleshooting items 20–27; ConnectX-6 Lx evaluated and rejected; open items updated. Companion document: install-procedure.md. |
