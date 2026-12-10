---
title: "Home Lab — AI Compute, InfiniBand/RoCE Fabric & Kubernetes"
subtitle: "Architecture, Configuration, Operations and Certification Lab — A to Z"
author: "Athman Benhamena"
date: "Revision 1.9 — 9 December 2026"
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
| Rail 0 | InfiniBand QDR (40 Gb/s), IPoIB `10.10.10.0/24` — **links Active since 8 December 2026**; RDMA 6.5 Gb/s (PCIe x1 limit), 1.5 µs |
| Rail 1 | Ethernet 10GbE, RoCE v1 (hardware) + Soft-RoCE v2, `10.10.20.0/24` |
| Monitoring | **kube-prometheus-stack** in Kubernetes on storage-01 (Prometheus Operator, Prometheus, Grafana, Alertmanager), **DCGM Exporter** on eagle; nodes, GPU, ZFS, NFS, InfiniBand counters, Kubernetes |
| Remote access | **Tailscale** tailnet on all three machines; subnet route `192.168.50.0/24` for Grafana, Headlamp and SSH from anywhere |
| AI applications | Ollama on eagle (management network only); **Open WebUI in Kubernetes** on storage-01 (`http://192.168.50.12:30080`); **n8n** on storage-01 (`http://192.168.50.12:30678`) |
| Automation | **Ansible** on storage-01 (`~/ansible`): `baseline.yml` (configuration as code, drift detection), `health.yml` (23 acceptance checks) |
| Alerting | 7 lab rules → Alertmanager → **Slack `#lab-alerts`** (private workspace), plus **AI triage** by n8n with `gemma4` on eagle |
| Public showcase | GitHub `bathmane65/ai-infiniband-homelab` (sanitized docs and configs) |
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
| HCA | ConnectX-3 VPI `MCX354A-QCBT`, PCI `0000:05:00.0`, in a **PCIe 3.0 x1** slot (the only x16 slot holds the GPU) |
| OS / kernel | Ubuntu 26.04.1 LTS, Linux 7.0.0-44-generic |
| Power supply | Segotep GM850W (850 W) |
| Workloads | Ollama (bound to `192.168.50.11:11434`, one model loaded at a time), OptiX Cycles render agent (`blender-agent.py`), QLoRA fine-tuning, custom GPU exporter (`:9835`), **DCGM Exporter** pod (Kubernetes) |
| Tailscale | `100.64.0.11` |

## 3.2 storage-01 — Storage server / Kubernetes control plane / Subnet Manager

| Component | Detail |
| :--- | :--- |
| CPU / RAM | 12 threads, 30 GiB RAM (no swap) |
| Motherboard | GIGABYTE B650 Eagle AX (AM5), same model as eagle; CPU x16 slot `PCIEX16` **free** |
| Storage — OS | `nvme0n1` Kingston NV3 1 TB NVMe (`SNV3S1000G`), 915 GiB root |
| Storage — data | `sda`, `sdb`: 2 × T-FORCE 1 TB SATA SSD, ZFS stripe `datapool` (~1.8 TB) — **2 identical SSDs planned**, to be attached as mirrors (RAID 10) |
| GPU | None |
| 1GbE NIC | MAC `02:00:00:00:50:12` → named `mgmt0` |
| Wi-Fi | `wlp6s0` |
| HCA | ConnectX-3 VPI `MCX354A-QCBT` (EC rev AA), PCI `0000:04:00.0`, PSID `MT_1090110018`, firmware 2.35.5100, in a **PCIe 3.0 x1** slot |
| OS | Ubuntu 26.04.1 LTS |
| Power supply | Thermaltake Toughpower GT 850W |
| Roles | Kubernetes control plane (schedulable), OpenSM (rail 0, priority 10), ZFS + NFS server, Headlamp, **monitoring stack** (Prometheus, Grafana, Alertmanager, kube-state-metrics; all pods pinned here), **Open WebUI** and **n8n** (namespace `apps`), **Ansible control node** (`~/ansible`), GitHub working copies (`~/showcase`), Docker (firmware-tool container), Helm |
| Tailscale | `100.64.0.12` |

## 3.3 ubnvme — Portable management & monitoring station

| Component | Detail |
| :--- | :--- |
| Model | Lenovo V15 G4 ABP |
| CPU / RAM | AMD Ryzen 7 7730U (8C/16T), 40 GB DDR4 (36 GiB usable) |
| Storage | 1 TB WD Green SN350 NVMe + 1 TB Kingston SNV3S1000G in USB enclosure (`/mnt/extnvme`) |
| GPU | Integrated Radeon Vega 8 |
| Network | 1GbE `enp1s0` (management), Wi-Fi `wlp2s0` (Internet) |
| Roles | Node Exporter (Docker), Open WebUI (being retired: replaced by the Kubernetes deployment on storage-01), AnythingLLM, Codex CLI, **Claude Code** (`~/claude` on the ZFS pool), browser station for Grafana/Headlamp. **Not a Kubernetes node.** Prometheus and Grafana were moved off the laptop on 7 December 2026. |
| Tailscale | `100.64.0.20` |

## 3.4 Network hardware

| Item | Detail |
| :--- | :--- |
| Management switch | Netgear 300 unmanaged Gigabit switch |
| Data cables | 2 × 3 m QSFP passive copper DAC (`MC2206130-003`-compatible, QDR/40G) — **installed 8 December 2026**; port 1 links at 40 (QDR), port 2 at 10 GbE |
| Cabling rule | HCA port 1 ↔ port 1 (rail 0), port 2 ↔ port 2 (rail 1) |

## 3.5 Adapter capabilities and limits (ConnectX-3 `MCX354A-QCBT`)

- **QDR / 10GbE SKU.** InfiniBand runs at QDR (40 Gb/s signalling, ~32 Gb/s usable, about 3–4 GB/s measured). Ethernet runs at 10GbE. FDR (56 Gb/s) and 40/56GbE need the `-FCBT` SKU.
- **RoCE v1 only** in hardware. RoCEv2 requires ConnectX-3 Pro or later; this lab uses **Soft-RoCE** (`rdma_rxe`) to practise RoCEv2.
- **End of life.** NVIDIA's MLNX_OFED dropped ConnectX-3 after the 4.9 LTS branch. The lab uses the inbox kernel drivers (`mlx4_core`, `mlx4_ib`, `mlx4_en`, `ib_ipoib`) and distribution `rdma-core`.
- **Firmware tools.** `mstflint`/`mstconfig` 4.33 shipped with Ubuntu 26.04 **crash (segmentation fault)** on ConnectX-3. Use version 4.21 from an Ubuntu 22.04 container (Section 6.5).
- **PCIe slots (measured 8 December 2026).** Both HCAs run at **PCIe 3.0 x1** (card maximum x8): `/sys/bus/pci/devices/<addr>/current_link_width` = 1. On the B650 Eagle AX every slot except `PCIEX16` runs PCIe 3.0 x1 (`PCIEX1_1`, `PCIEX1_2`, `PCIEX1_3`; the BIOS slot table wrongly lists one as x4). One Gen3 lane carries ~7.9 Gb/s raw, so RDMA peaks at **6.5 Gb/s**, shared by both ports. Latency, OpenSM, IPoIB, RoCE and every diagnostic tool are unaffected. Options if full bandwidth is ever needed: storage-01's card to its free `PCIEX16` slot (x8), and an M.2-to-PCIe x4 riser on eagle's chipset M.2 socket `M2C_SB` (Gen3 x4 ≈ 25 Gb/s). Decision: keep x1, the lab is for learning.

---

# 4. Network Architecture

## 4.1 Network roles

| Network | Medium | Subnet | Job |
| :--- | :--- | :--- | :--- |
| Internet | Wi-Fi on each machine | `192.168.1.0/24` (DHCP) | Internet, package updates, image pulls. **The only default route on every machine.** |
| Management / Kubernetes | 1GbE copper, Netgear 300 | `192.168.50.0/24` | SSH, Grafana/Prometheus, Open WebUI → Ollama, Kubernetes API, node and pod traffic. **No gateway.** |
| Rail 0 (lab) | QSFP DAC, port 1 | `10.10.10.0/24` | InfiniBand: subnet manager, IPoIB, RDMA verbs, NFS over RDMA |
| Rail 1 (lab) | QSFP DAC, port 2 | `10.10.20.0/24` | Ethernet 10GbE: RoCE v1, Soft-RoCE v2, PFC / jumbo frames |
| Tailnet (overlay) | Tailscale over the Internet | `100.64.0.0/10` + subnet route `192.168.50.0/24` | Remote access to the management network (Grafana, Headlamp, SSH) when the owner is away. No ports opened on the home router. |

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
| **Open WebUI in Kubernetes on storage-01**, Ollama stays on eagle | The front end must be reachable when the laptop is away and its chats must live on the pool; the GPU node keeps its RAM and VRAM for models. |
| Public GitHub showcase separate from the working lab | Only sanitized files are published; identifiers, secrets and schedule never leave the lab. |
| **Tailscale** for remote access | WireGuard-based, no port forwarding, free for personal use; one subnet route exposes the management network to the owner's devices only. |
| ZFS stripe now, mirrors later | Lab data is not sensitive; full 1.8 TB now. Two identical SSDs will be attached to give RAID 10 without moving data. |
| Headlamp as the Kubernetes web UI | The classic Kubernetes Dashboard is archived; Headlamp is its official successor. |
| Claude Code on ubnvme, working in `~/claude` on the pool | ubnvme is the admin station (not a cluster node); everything the agent writes lands on storage-01's ZFS pool. |
| Hostname guard at the top of every command block | Commands ran on the wrong machine several times. The guard is now an `if … then … else echo STOP; fi` block, so nothing runs on the wrong node (the earlier `\|\| echo STOP` form only printed a warning). |
| **Ansible** for configuration and health checks, run from storage-01 | The documented configuration becomes code: a dry run (`--check --diff`) shows any drift. The first preview found a documented fix that had never been applied (troubleshooting 35). |
| Alerts go **directly** from Alertmanager to Slack; n8n is an extra path | Notifications must not depend on the automation tool. If n8n or Ollama is down, alerts still arrive. |
| AI triage with a **local** model (`gemma4` on eagle), grounded per alert | No lab data leaves the house. A small model is only reliable when its prompt holds the facts it needs: n8n gives it the commands that match each alert. |
| Secrets only in Kubernetes secrets or n8n's encrypted store | Webhook URL, bot token and keys never appear in values files, manifests or the public repository. |
| HCAs stay in PCIe x1 slots | Full bandwidth would need a riser on eagle; the exam topics need working links, not peak throughput. |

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
ExecStart=/usr/sbin/opensm -g %i -p 10 -L 100 -e -f /var/log/opensm-%i.log
Restart=on-failure
TimeoutStopSec=10

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl disable --now opensm
sudo systemctl enable --now opensm@0x0002c90300000002
```

Before the DAC is connected the log shows `SM port is down` — expected. Once linked, look for `SUBNET UP` / `Entering MASTER state`.

`-L 100` caps the log at 100 MB and `-e` clears it at each start. Without them, a looping SM can fill the root disk (troubleshooting item 49, case 12: 1.6 TB in a few days on the two nodes).

**Standby SM on eagle (as built 9 December 2026).** eagle runs a second instance on its rail-0 GUID at priority 5, so storage-01 (priority 10) stays master and eagle takes over if it stops. Same template plus a drop-in that changes only the priority:

```bash
sudo mkdir -p /etc/systemd/system/opensm@0x0002c90300000001.service.d
printf '[Service]\nExecStart=\nExecStart=/usr/sbin/opensm -g %%i -p 5 -L 100 -e -f /var/log/opensm-%%i.log\n' \
  | sudo tee /etc/systemd/system/opensm@0x0002c90300000001.service.d/override.conf
sudo systemctl daemon-reload && sudo systemctl enable --now opensm@0x0002c90300000001
sudo sminfo        # storage-01's GUID, priority 10, SMINFO_MASTER
```

**Reboots.** The HCA can also be torn down at **shutdown** while OpenSM is still running: on 10 December eagle's SM looped for about 90 s (the default stop timeout) and wrote 5.6 GB before it was killed. `TimeoutStopSec=10` and `-L 100` bound both the time and the size. After a reboot, `ls -lh /var/log/opensm-*` should show kilobytes.

**Rules:** an OpenSM instance only on an InfiniBand port (never on port 2, which is Ethernet); restart it after any port-type change or `mlx4` reload; `ls /etc/systemd/system/*.wants/ | grep -i opensm` lists one instance per node.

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
| Bandwidth | `ib_write_bw -d ibp5s0 -i 1 -F --report_gbits` (server, eagle) / `ib_write_bw -d ibp4s0 -i 1 -F --report_gbits 10.10.10.1` (client) | **6.49 Gb/s** measured (PCIe 3.0 x1 limit; QDR alone would give ~25–31 Gb/s) |
| Latency | `ib_write_lat -d ibp5s0 -i 1 -F` / `ib_write_lat -d ibp4s0 -i 1 -F 10.10.10.1` | **1.52 µs** average measured |

On Ubuntu 26.04 the RDMA device is renamed after its network interface: **`ibp4s0`** (storage-01) and **`ibp5s0`** (eagle), not `mlx4_0`. `-d` takes these names (`ibv_devices`, `rdma link`).

## 7.2 Rail 1 — Ethernet / RoCE

- **RoCE v1 (hardware):** `ib_write_bw -d ibp4s0 -i 2 -R -F --report_gbits 10.10.20.1` (`-R` = `rdma_cm`, which picks the GID from the IP). The GID table (`/sys/class/infiniband/<dev>/ports/2/gids/N`, type in `gid_attrs/types/N`) holds **RoCE v1 entries only**: index 0 = IPv6 link-local derived from the MAC (EUI-64: insert `ff:fe`, flip bit 7 of the first byte, `02` → `00`), index 1 = IPv4-mapped `::ffff:0a0a:1402` (`10.10.20.2`).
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
- **Switching rail 1 to InfiniBand for an exercise:** `echo ib > /sys/bus/pci/devices/<pci>/mlx4_port2` on **both** hosts (then a second OpenSM instance is needed for port 2). The pinning service restores Ethernet at the next boot. **Before switching back, stop and disable the port-2 OpenSM instance**, and restart the rail-0 instance: the type change resets the HCA (troubleshooting item 49).

## 7.3 Fault drills (troubleshooting practice)

1. Stop OpenSM → ports drop to `Initializing`; diagnose with `ibstat`, `sminfo`.
2. Cross the cables (port 1 ↔ port 2) → mode mismatch, no link; diagnose with `ibnetdiscover`, `ip -br link`.
3. Set IPoIB to datagram mode on one side → MTU mismatch symptoms.
4. Pull a DAC during `ib_write_bw` → watch error counters with `perfquery`.
5. Run `ibdiagnet` before and after each drill.

## 7.4 Baselines (8 December 2026, first traffic on the DACs)

| Test | Result |
| :--- | :--- |
| Rail 0 InfiniBand link | Active, QDR 4x (40 Gb/s), LID 1 ↔ 2 via OpenSM |
| Rail 1 Ethernet link | Active, 10 GbE, MTU 9000 verified end to end (`ping -M do -s 8972 10.10.20.1`) |
| IPoIB | Connected mode, MTU 65520, 0.12 ms ping (first packet 3 ms: path record query to OpenSM) |
| RDMA write, InfiniBand | 6.49 Gb/s (PCIe Gen3 x1 limit), latency 1.52 µs avg, 99.9 % 2.24 µs |
| RDMA write, RoCE v1 | 6.49 Gb/s, latency 1.70 µs avg, 99.9 % 5.13 µs |
| Both rails together | 2.46 + 4.10 = 6.56 Gb/s: the two ports share one PCIe lane |
| Root cause of the bandwidth cap | Both cards in PCIe 3.0 x1 slots (Section 3.5) |

**How the cap was isolated:** latency normal for QDR, so the link was healthy; bandwidth matched one Gen3 lane; `/sys/bus/pci/devices/<addr>/current_link_width` = 1 on both nodes (`max_link_width` = 8); both rails at once summed to one rail; the motherboard manual confirmed the x1 wiring.

**InfiniBand vs RoCE on the same card:** RoCE has no LIDs (no subnet manager on Ethernet) and addresses peers by GID; Ethernet is lossy by design, so its tail latency is higher. A switched RoCE fabric needs PFC and ECN/DCQCN; InfiniBand's credit-based flow control is lossless by design.

Spreadsheet copy: *Fabric Bring-up Results – Dec 8 2026* (Claude Sheet) and `Fabric Bring-up Results 2026-12-08.xlsx`. Public copy: `results/fabric-bringup-2026-12-08.md` in the GitHub showcase.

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
| `datapool/openwebui` | `/datapool/openwebui` | Local PV for Open WebUI (10 Gi): users, chats, documents. Not exported. |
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

1. `nfs-rdma` StorageClass on rail 0 (rail 0 is up since 8 December 2026).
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
| Helm chart | `prometheus-community/kube-prometheus-stack` **94.5.0**, release `kps` (revision 4), namespace `monitoring`. Upgrades always pin the version and stack the values: `-f ~/kps-values-current.yaml -f ~/kps-alerting.yaml` |
| Prometheus | v3.16.0, NodePort **30090**, retention **90 d**, 50 Gi local PV, all `*SelectorNilUsesHelmValues: false` (selects every ServiceMonitor/PodMonitor/rule in the cluster) |
| Prometheus Operator / config reloader | v0.95.2 |
| Alertmanager | v0.35.1, NodePort **30903**, 2 Gi local PV; receivers `slack-lab` (Slack) and `n8n-triage` (webhook); values `~/kps-alerting.yaml` (Section 10.11) |
| Alert rules | PrometheusRule `monitoring/lab-alerts`, 6 rules, manifest `~/lab-alerts.yaml` (Section 10.11) |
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
| Open WebUI | 3000 (internal 8080) | Old copy, to be removed after the Kubernetes deployment is confirmed (Section 10.8) |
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

## 10.8 AI applications: Ollama and Open WebUI

Since 7 December 2026 the chat front end runs **in Kubernetes on storage-01** and talks to Ollama on eagle over the management network. The laptop copy of Open WebUI is being retired.

```text
 browser (LAN or tailnet)                storage-01 (always on)                     eagle (GPU)
 http://192.168.50.12:30080  ──────▶  Open WebUI pod (ns apps, NodePort 30080) ──▶  Ollama 192.168.50.11:11434
                                        data: local PV on datapool/openwebui          models on nvme0n1 (~123 GB)
```

**Ollama (eagle, outside Kubernetes)**: systemd drop-in `/etc/systemd/system/ollama.service.d/override.conf`:

```ini
[Service]
Environment="OLLAMA_HOST=192.168.50.11:11434"
Environment="OLLAMA_MAX_LOADED_MODELS=1"
Environment="OLLAMA_CONTEXT_LENGTH=8192"
Environment="OLLAMA_GPU_OVERHEAD=536870912"
```

| Setting | Why |
| :--- | :--- |
| `OLLAMA_HOST=192.168.50.11:11434` | Listen on the management network only (it was `127.0.0.1`, unreachable from the cluster; never on Wi-Fi: Ollama has no authentication) |
| `OLLAMA_MAX_LOADED_MODELS=1` | Switching models unloads the previous one, so two models never compete for 12 GB of VRAM |
| `OLLAMA_CONTEXT_LENGTH=8192` | Smaller default KV cache; prevents out-of-memory on large models |
| `OLLAMA_GPU_OVERHEAD=512 MiB` | VRAM kept free for the desktop session and compute buffers |

The `ollama` command on eagle needs `export OLLAMA_HOST=192.168.50.11:11434` (in `~/.bashrc`). Tools on eagle that called `localhost:11434` must use the management address.

**Open WebUI (storage-01, Kubernetes)**

| Item | Value |
| :--- | :--- |
| Namespace | `apps` |
| Image | `ghcr.io/open-webui/open-webui:main`, `Recreate` strategy, `nodeSelector kubernetes.io/hostname=storage-01` |
| Storage | ZFS dataset `datapool/openwebui` → PV `apps-openwebui` (10 Gi, `local-zfs`, `Retain`) → PVC `openwebui-data` mounted at `/app/backend/data` |
| Secret | `apps/openwebui-secret` (`WEBUI_SECRET_KEY`, random, never displayed) |
| Backend | `OLLAMA_BASE_URL=http://192.168.50.11:11434` |
| Resources | request 250m CPU / 1 Gi, limit 4 Gi memory; readiness probe `/health` |
| URL | `http://192.168.50.12:30080` (management network or tailnet) |
| Manifests | `~/openwebui-pv.yaml`, `~/openwebui.yaml` on storage-01 |
| Admin | First account created is the admin; new sign-ups to be disabled |
| RAG embeddings | Planned: engine Ollama, model `bge-m3` (runs on eagle's GPU, keeps the pod small) |

Custom presets (Workspace → Models) are the place for per-model settings such as a smaller context length for large models, or an exam-tutor system prompt.

**Models on eagle (7 December 2026) and fit on the RTX 3060 (12 GB)**

| Model | Size | Placement |
| :--- | :--- | :--- |
| `bge-m3` (embeddings), `glm-ocr`, `glm-ocr-16k`, `deepseek-r1`, `gemma4` | 1–7 GB | Fully on GPU, fast |
| `gpt-oss`, `gpt-oss-codex` | 13 GB | Mostly on GPU |
| `mistral-small3.2`, `qwen3.8`, `qwen3-coder` | 15–18 GB | Split GPU/RAM, slower |
| `nemotron-3.5-bolt`, `nemotron-3.5-lightning` | 24–25 GB | About half in RAM; use context ≤ 8k; better after the 64 GB RAM upgrade |
| `qwen4:35b-a3b` (not pulled) | 36–37 GB | Only after the RAM upgrade (12 GB VRAM + 64 GB RAM); mixture-of-experts, ~3 B active parameters |

Ollama uses VRAM that Kubernetes cannot see: unload models (`ollama stop MODEL`) before GPU pods.

`gemma4` is the model used by the n8n alert triage (Section 10.11). It "thinks" before answering by default; the triage calls it with `think: false`, otherwise the hidden reasoning can use the whole token budget and the answer comes back empty.

## 10.9 GitHub repositories

| Repository | Visibility | Content |
| :--- | :--- | :--- |
| `bathmane65/ai-infiniband-homelab` | Public | **Sanitized** showcase: README with diagram and screenshots, architecture and install docs, Kubernetes manifests, Helm values, Grafana dashboards, fabric configs, **fabric results** (`results/`), **Ansible** (`automation/ansible/`), **alerting** (`alerting/`: rules, Alertmanager values, n8n workflow), troubleshooting case studies, lint workflow (yamllint, kubeconform, JSON, gitleaks) |
| `bathmane65/bathmane65` | Public | Profile README: summary, certifications with verification links, projects, toolbox; `certificates/` holds the four NVIDIA Academy course PDFs |

**Sanitizing rule for anything public:** MAC addresses, port GUIDs, disk serials and UUIDs, Tailscale addresses, location and schedule are replaced or removed; no tokens, passwords, kubeconfig or join commands. Private addresses (`192.168.50.x`, `10.10.x.x`) are acceptable.

**Working copies** on storage-01: `~/showcase/ai-infiniband-homelab` and `~/showcase/profile`. Push access: SSH key `~/.ssh/id_ed25519_github` (registered on GitHub as `storage-01`, Authentication key), selected for `github.com` in `~/.ssh/config`. Commit identity: `Athman Benhamena <285194678+bathmane65@users.noreply.github.com>` (private e-mail kept off public history).

```bash
cd ~/showcase/ai-infiniband-homelab
git pull                      # always first: edits may have been made on github.com
# edit / copy files
git status                    # check that no secret is listed
git add . && git commit -m "describe the change" && git push
```

`publish.sh` was a one-time script that recreates the history from scratch: do not run it again.

Updates since then are delivered as a zip plus an `apply_update.py` script that edits the README and troubleshooting files in place (safe to run twice), followed by a sanitize `grep` and a normal commit. Commits by the owner carry no AI co-author line unless chosen.

## 10.10 Automation: Ansible

| Item | Value |
| :--- | :--- |
| Control node | storage-01, project `~/ansible` (managed node storage-01 via `ansible_connection=local`, eagle via SSH) |
| Version | Ubuntu package `ansible` (ansible-core 2.16+); Python 3.14 on both nodes |
| SSH | Dedicated key `~/.ssh/id_ed25519_ansible` (no passphrase), copied to `athman@192.168.50.11` |
| sudo | `become_exe = sudo.ws` in `ansible.cfg`: Ubuntu 26.04's default sudo (**sudo-rs**) wraps Ansible's password prompt and makes `-K` time out; classic sudo is still installed as `sudo.ws` |
| Inventory | Groups `lab`, `gpu` (eagle), `control_plane` (storage-01); host_vars hold `mgmt_ip`, `wifi_if`, `hca_pci`, `rail0_if`, `opensm_guid`, `hosts_col` |

| Playbook | What it does | sudo |
| :--- | :--- | :---: |
| `playbooks/health.yml` | 23 checks: `mgmt0` address, default route via Wi-Fi only, HCA port types, pinning service, Tailscale, root fs < 85 %, node exporter answering (both nodes); eagle: Ollama on `192.168.50.11:11434` only, GPU visible, `/data` mounted; storage-01: OpenSM active, ZFS healthy, `datapool` < 80 %, NFS active, all Kubernetes nodes Ready, no pod outside Running/Succeeded. Writes `reports/health-<date>.txt` and exits non-zero on any FAIL | no |
| `playbooks/baseline.yml` | `/etc/hosts` lab names (aligned per node with `hosts_col`), diagnostic packages, NetworkManager `no-auto-default`, Kubernetes modules and sysctl, `mlx4` port types, pinning service enabled, Ollama drop-in (eagle), node exporter address and boot-order drop-in (storage-01) | `-K` |

```bash
cd ~/ansible
ansible-playbook playbooks/health.yml                       # read-only, any time
ansible-playbook playbooks/baseline.yml -K --check --diff   # drift preview: changes nothing
ansible-playbook playbooks/baseline.yml -K                  # apply
```

On the built lab `baseline.yml` reports **`changed=0`** on both nodes: any `changed` in a preview is drift from the documented state. `reports/` contains Tailscale addresses and account names and is never published.

## 10.11 Alerting and AI triage

```text
 Prometheus rules ──► Alertmanager ──┬──► Slack #lab-alerts            (direct; works if n8n is down)
 (lab-alerts, 6)       (kps, 30903)   │      [FIRING] red / [RESOLVED] green "Recovered"
                                      └──► n8n webhook ──► gemma4 on eagle ──► Slack (Lab Assistant)
                                           (apps, 30678)    (think:false)       "AI triage: <alert>"
```

**Rules** (`~/lab-alerts.yaml`, PrometheusRule `monitoring/lab-alerts`):

| Alert | Expression (summary) | For | Severity |
| :--- | :--- | :---: | :--- |
| `LabTargetDown` | `up{job=~"node_exporter\|nvidia_gpu\|dcgm-exporter"} == 0`, ubnvme excluded (laptop often off) | 2 m | critical |
| `InfiniBandPortDown` | `node_infiniband_state_id != 4` (4 = Active) | 2 m | critical |
| `GPUHot` | `max by (gpu) (DCGM_FI_DEV_GPU_TEMP_CELSIUS) > 80` | 5 m | warning |
| `RootFilesystemFull` | `/` used > 85 % | 10 m | warning |
| `RootFilesystemFillingUp` | `predict_linear` over 6 h says `/` is full within 24 h (and < 40 % free) | 30 m | warning |
| `DatapoolFull` | `/datapool` used > 80 % | 10 m | warning |
| `ZFSPoolDegraded` | `node_zfs_zpool_state{state!="online"} == 1` | 1 m | critical |

**Alertmanager** (`~/kps-alerting.yaml`, stacked on `~/kps-values-current.yaml`):

| Setting | Value |
| :--- | :--- |
| Routes | 1) `n8n-triage` for every alert except `Watchdog`/`InfoInhibitor`, `continue: true`; 2–3) `Watchdog`, `InfoInhibitor` → `null`; 4) **catch-all `slack-lab`**. The catch-all is required: once any child route matches, the top-level receiver is no longer used. Check with `amtool config routes test --config.file=/etc/alertmanager/config_out/alertmanager.env.yaml alertname=X` in the pod. |
| Grouping | `group_by [alertname, instance]`, wait 30 s, interval 5 m, repeat 4 h; chart inhibit rules (critical mutes warning) |
| `slack-lab` | `api_url_file: /etc/alertmanager/secrets/alertmanager-slack/webhook-url` (secret `monitoring/alertmanager-slack` from `~/.secrets/slack-webhook-url`, mounted via `alertmanagerSpec.secrets`); `send_resolved: true`; firing shows severity, summary, description; resolved shows "✅ Recovered: <alert> on <instance>" |
| `n8n-triage` | `http://n8n.apps.svc.cluster.local:5678/webhook/alertmanager`, `send_resolved: false`, `max_alerts: 5` |
| Title links | `alertmanagerSpec.externalUrl: http://192.168.50.12:30903` (otherwise Slack links point to the in-cluster name) |

**Slack** (private workspace, free plan after the Pro trial ends 6 January 2027, max 10 apps):

| App | Permission | Use |
| :--- | :--- | :--- |
| `Alertmanager` | `incoming-webhook` → `#lab-alerts` | Direct alerts. Webhook URL rotated on 8 December 2026 after it appeared in a screenshot. |
| `Lab Assistant` | bot scope `chat:write`, member of `#lab-alerts` | n8n posts. Bot token stored only as an n8n credential (Access Token, allowed domain `slack.com`). |

**n8n** (`~/n8n.yaml`, namespace `apps`):

| Item | Value |
| :--- | :--- |
| Image | `docker.n8n.io/n8nio/n8n:2.27.4` (pinned; n8n releases weekly), `Recreate`, pinned to storage-01, runs as UID 1000 |
| Storage | ZFS dataset `datapool/n8n` → PV `n8n-data` 5 Gi (`local-zfs`, `Retain`) → `/home/node/.n8n` (SQLite, workflows, encrypted credentials) |
| Secret | `apps/n8n-secrets` key `encryption-key` from `~/.secrets/n8n-encryption-key` (**back it up**: losing it makes stored credentials unreadable) |
| Settings | `N8N_SECURE_COOKIE=false` (plain HTTP on LAN/tailnet), `WEBHOOK_URL=http://192.168.50.12:30678/`, telemetry and version notifications off, time zone America/Los_Angeles |
| URL | `http://192.168.50.12:30678`, owner account created on first visit; MCP access left disabled |
| Publishing | A workflow's production webhook only exists after **Publish** (version dialog); Ctrl+S saves a draft only |

**Workflow "Lab alert triage"** (published v6): Webhook `POST /webhook/alertmanager` → Code node (keeps firing alerts, builds the prompt) → HTTP Request to `http://192.168.50.11:11434/api/generate` (`gemma4`, `think: false`, `num_predict: 400`, `temperature: 0.2`, timeout 180 s) → Slack node (`#lab-alerts`, "Include Link to Workflow" **off**). The Code node gives the model the lab context plus **only the commands for that alert type** (node exporter, InfiniBand, GPU, disk, ZFS, or a general list). Message footer: "Generated by gemma4 on eagle. Verify before acting."

**Prompt lessons (8 December 2026):** v1 returned an empty answer (thinking used the token budget); v2 stated InfiniBand state 1 as "operational" (it is **Down**) until reference facts were added; v3 used the real unit name but still suggested `ibstat` for a node exporter alert; v5 (per-alert command lists) gave three correct checks. With a small model, narrowing the input works better than adding instructions.

**Tests:** fake alert `curl -X POST http://192.168.50.12:30678/webhook/alertmanager -H 'Content-Type: application/json' -d '{"status":"firing","alerts":[…]}'`; real alert by stopping `prometheus-node-exporter` on storage-01 for 3½ minutes (firing ≈ 2¼ min after the stop, resolved ≤ 5 min after the restart). Before planned maintenance, add a **Silence** in the Alertmanager UI.

---

# 11. Security

- **SSH (target state):** key-based only (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin prohibit-password`). Trust flows from ubnvme to the nodes; the ubnvme key is passphrase-protected (the laptop is portable). **Status 7 December 2026: eagle still accepts passwords** (`ssh eagle` from storage-01 asked for one); switching to key-only is an open item.
- **Firewall (open item, deferred by the owner until the build is complete):** `ufw` default deny incoming on the Wi-Fi interfaces (`wlp7s0`, `wlp6s0`, `wlp2s0`); allow `mgmt0`, `ibp*`, `rail1`, `tailscale0`, the pod CIDR `10.244.0.0/16` and the service CIDR; `ufw default allow routed` (Kubernetes forwards traffic).
- **Wi-Fi exposure:** all machines are on the home Wi-Fi with public IPv6 addresses. Services must listen on the management address only. Audit with `sudo ss -tulnp | grep -vE '127\.0\.0|192\.168\.50|10\.10\.|100\.'`.
- **Remote access:** only through Tailscale (WireGuard). Nothing is port-forwarded on the home router. Tailnet access is limited to the owner's account; review devices in the admin console regularly.
- **Docker bypasses ufw:** on ubnvme, bind published ports to `192.168.50.20` in Compose and add `iptables -I DOCKER-USER -i wlp2s0 -j DROP`.
- **Ollama** has no authentication: it listens on `192.168.50.11:11434` only (done 7 December 2026). **Open WebUI** has its own accounts: the first one is the admin; disable new sign-ups.
- **Fabric isolation:** rails have no gateway and are not advertised (not in the Tailscale subnet route). Kubernetes requires `net.ipv4.ip_forward=1`, so isolation relies on addressing and firewalling.
- **Kubernetes:** the API server (`192.168.50.12:6443`) and all NodePorts (Headlamp 32554, Grafana 30300, Prometheus 30090, Alertmanager 30903, Open WebUI 30080, n8n 30678) are bound to the management network only (`nodePortAddresses`). Prometheus and Alertmanager have no login: reachable only from the management network and the tailnet.
- **Tokens and secrets:** Headlamp token (30 days, `~/headlamp-token.txt` on storage-01, mode 600). Grafana admin password in secret `monitoring/grafana-admin` (typed with `read -s`, never on the command line). The old `prometheus-external` service account and its 1-year token were **deleted** on 7 December 2026 (token file removed from ubnvme). Never paste tokens or passwords in chats or notes; cancel a leaked token by recreating its service account.
- **Alerting secrets:** Slack webhook URL only in `~/.secrets/slack-webhook-url` (mode 600) and secret `monitoring/alertmanager-slack`, read by Alertmanager as a file (never in values files). It was rotated on 8 December 2026 after appearing in a screenshot. The `Lab Assistant` bot token exists only inside n8n, encrypted with `N8N_ENCRYPTION_KEY`. Slack app pages also show client secret, signing secret and tokens: keep them hidden in screenshots.
- **n8n:** owner account with a strong password; MCP access off; workflow credentials never exported (`credentials` are not part of a workflow export, only their names).
- **Ansible:** dedicated key `~/.ssh/id_ed25519_ansible` for storage-01 → eagle; sudo password typed at the `-K` prompt only (never `-e ansible_become_pass=…`, where a `$` in the password would also be expanded by the shell).
- **GitHub:** public repositories hold sanitized files only (Section 10.9); the storage-01 GitHub key can push to all of the account's repositories (a per-repository deploy key would be stricter).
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

Preferred: one command on storage-01, covering both nodes (Section 10.10):

```bash
cd ~/ansible && ansible-playbook playbooks/health.yml 2>&1 | grep -E "FAIL|All checks|failed -"
```

Manual equivalent:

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
| `ansible-playbook playbooks/baseline.yml -K --check --diff` → expect `changed=0` | Weekly and after any manual change |
| Review n8n and Ollama versions (n8n image is pinned in `~/n8n.yaml`) | Quarterly |
| Silence alerts in Alertmanager before planned maintenance (reboot, re-cabling) | Before each maintenance |
| Test the alert path (stop the storage-01 node exporter for 3½ min) | After any Alertmanager or n8n change |

---

# 13. Troubleshooting Log (7–8 December 2026)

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
| 28 | Open WebUI pod could not reach Ollama: `curl http://192.168.50.11:11434/api/tags` returned nothing | Ollama listened on `127.0.0.1:11434` only (no `OLLAMA_HOST`) | systemd drop-in `OLLAMA_HOST=192.168.50.11:11434`; `export OLLAMA_HOST=…` for the CLI |
| 29 | `cudaMalloc failed: out of memory` / `failed to allocate compute pp buffers` with `nemotron-3.5-bolt` (24 GB) | Model split GPU/RAM left no VRAM for compute buffers and KV cache | `OLLAMA_MAX_LOADED_MODELS=1`, `OLLAMA_CONTEXT_LENGTH=8192`, `OLLAMA_GPU_OVERHEAD=512 MiB`; smaller context per preset if needed |
| 30 | "No models yet" in Open WebUI → Workspace → Models | That page lists custom presets only | Ollama models are in the chat model selector and Admin Panel → Settings → Models |
| 31 | `publish.sh` stopped: "GitHub SSH key not set up" although the key worked | `ssh -T git@github.com` always exits 1; with `set -o pipefail` the check failed | Capture the output first (`GH_OUT=$(ssh -T … \|\| true)`), then `grep` |
| 32 | `git commit`: "Author identity unknown", then a placeholder e-mail typed literally | No `user.email`; a placeholder in the command was copied as-is | `git config --global user.email` set to the GitHub no-reply address before the first push |
| 33 | `ansible-playbook … -K` timed out: `Timed out waiting for become success or become password prompt` | Ubuntu 26.04's default `sudo` is **sudo-rs**, which wraps Ansible's prompt (`[sudo: [sudo via ansible, key=…] password:] Password:`) | `become_exe = sudo.ws` in `ansible.cfg` (classic sudo, setuid root on both nodes) |
| 34 | First baseline preview wanted to rewrite every lab line in `/etc/hosts` | Correct content, different spacing (names at column 17 on storage-01, 16 on eagle) | Per-node `hosts_col`; preview reports `ok` |
| 35 | Baseline preview: eagle's Ollama drop-in held only `OLLAMA_HOST` | The documented memory settings (item 29) had never been written to the file | Applied by `baseline.yml`; `changed=0` afterwards. A dry run against the documented state finds such gaps |
| 36 | After restarting both PCs, storage-01 node exporter DOWN in Prometheus (`connection refused`) | Bound to `192.168.50.12` before `mgmt0` had the address: `bind: cannot assign requested address`, no retry | Drop-in `After=network-online.target`, `Restart=on-failure`, `RestartSec=5` (in `baseline.yml`); node exporter check added to `health.yml` |
| 37 | `ib_write_bw` 6.49 Gb/s on a QDR link (expected 25–31) | Both HCAs in PCIe 3.0 x1 slots; both ports share the lane | Documented (Sections 3.5, 7.4); latency 1.52 µs proves the link healthy |
| 38 | RoCE GID table lists RoCE v1 only | ConnectX-3 (non-Pro) supports RoCE v1 in hardware | v1 works back to back; RoCE v2 via Soft-RoCE or ConnectX-3 Pro / ConnectX-4+ |
| 39 | `kubectl exec -l …` → `unknown shorthand flag: 'l'` | `kubectl exec` does not take a label selector | Use the pod name, or `deploy/<name>` |
| 40 | Rule check printed nothing right after `kubectl apply`, then the alertmanager route test showed the old routes | The operator and config reloader take more than 45 s to reload | Wait and re-check; compare the file with `/etc/alertmanager/config_out/alertmanager.env.yaml` |
| 41 | Slack webhook URL visible in a screenshot (sample `curl` box) | The app page shows the full URL | Webhook deleted and re-added (new URL), stored with `read -s`; screenshots of credential pages avoided |
| 42 | n8n production webhook `404 … not registered` | Workflow saved but not published (Publish opens a version dialog that must be confirmed); a browser test sends `GET` to a `POST` webhook | Publish confirmed; test with `curl -X POST` |
| 43 | `/invite @Lab Assistant` posted as plain text | Typed without the leading `/` | Channel → *Add agents and apps to this channel* → Lab Assistant → Add |
| 44 | AI triage message empty between title and footer | `gemma4` "thinks" by default; with `num_predict: 300` the reasoning used the budget, `response` empty | `think: false`, `num_predict: 400` |
| 45 | AI triage stated InfiniBand port state 1 = "operational", suggested `ibstat -p 1` and a wrong unit name | Small model answering from memory | Lab facts and per-alert command lists in the Code node (grounding); output checked before acting |
| 46 | Real alerts reached n8n but not the direct Slack receiver | Once a child route matches, the top-level receiver is not used; `continue: true` only continues to sibling routes | Catch-all `slack-lab` route at the end; verified with `amtool config routes test` |
| 47 | n8n footer "Automated with this n8n workflow" kept appearing | Adding the option *Include Link to Workflow* shows it **on** by default | Switch turned off, workflow re-published |
| 48 | Python one-liners in checks failed with `SyntaxError: unexpected character after line continuation character` | Backslash-escaped quotes inside an f-string in a shell one-liner | Scripts now use a quoted heredoc (`python3 - <<'EOF'`) |
| 49 | eagle and storage-01 root disks 100 % / 99 % full, ≈1.6 TB in `/var/log/opensm*` | Stale `opensm-rail@` units on eagle (one per port, from the rev 1.1 design) kept running after port 2 became Ethernet; after an HCA reset OpenSM looped on `umad_receiver: ERR 5404 … (Input/output error)`; no log limit | Logs truncated, stale units disabled; one SM per node on rail 0 with `-L 100 -e` (storage-01 master, eagle standby); case 12 |
| 50 | n8n, Open WebUI and the monitoring stack `FailedScheduling` (`untolerated taint`) | Full disk on storage-01 → `DiskPressure` → taint `node.kubernetes.io/disk-pressure:NoSchedule` and evictions | Disk freed; taint clears about 5 min after the last pressure (`systemctl restart kubelet` re-checks); evicted pods deleted with `--field-selector=status.phase=Failed` |
| 51 | `systemctl disable 'opensm*'` → `Unit opensm\x2a.service does not exist` | `enable`/`disable` take no glob patterns | Name each instance (`ls /etc/systemd/system/*.wants/`) |
| 52 | eagle OpenSM log 5.6 GB after a reboot | The loop ran during **shutdown** (HCA torn down while OpenSM was running) until the 90 s stop timeout; the corrected unit had never been written on eagle, so no `-L 100` | Unit rewritten: `-L 100 -e`, `TimeoutStopSec=10`, `After=… mlx4-port-types.service`; checked with `pgrep -a opensm` |

---

# 14. NCP-AIN Certification Plan

## 14.1 Exam domains and lab coverage

Weights from NVIDIA's NCP-AIN study guide. Coverage figures are the lab owner's working estimates.

| Domain | Weight | Where it is practised |
| :--- | :---: | :--- |
| NVIDIA InfiniBand Networking | 30% | **This lab, rail 0:** SM election and priority, LIDs/GUIDs, PKeys, IPoIB modes, MTU, link negotiation |
| NVIDIA Spectrum Networking | 30% | **NVIDIA DSX Air** (Cumulus Linux, NVUE, BGP/EVPN, RoCE QoS); rail 1 for host-side RoCE |
| Troubleshooting Tools | 20% | **This lab:** `ibstat`, `ibnetdiscover`, `iblinkinfo`, `perfquery`, `ibdiagnet`, `perftest` (baselines done 8 December 2026), GID tables, PCIe link width, fault drills |
| Automation & Configuration | 10% | **This lab:** Ansible on storage-01 (`baseline.yml`, `health.yml`, drift previews); next `fabric.yml`; NVUE in Air |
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
| `nfs-rdma` StorageClass and NFS over RDMA mount on rail 0 | Next |
| RDMA for pods: RDMA shared device plugin, Multus, IPoIB CNI, `ib_write_bw` between pods | Next |
| Ansible `fabric.yml`: port states and rates, OpenSM, GIDs, PCIe width, short `ib_write_lat` | Next |
| `externalUrl` for Alertmanager applied and Slack title links checked | Next session |
| n8n: daily `health.yml` report to Slack; error workflow (notify if the triage workflow fails) | Next |
| Back up `~/.secrets/n8n-encryption-key` outside the lab (password manager) | Next session |
| Optional M.2-to-PCIe x4 riser on eagle (`M2C_SB`) and storage-01 HCA to `PCIEX16`, for full-bandwidth baselines | Optional |
| Firewall (`ufw`) on all three machines; key-only SSH on eagle | Deferred until the build is complete |
| BIOS "Restore on AC Power Loss → On" on eagle and storage-01; unattended security updates without reboot | Planned |
| Record which node advertises the Tailscale subnet route (`tailscale status` / admin console) | Next session |
| Remove the `prometheus` and `grafana` services from ubnvme `~/monitoring-stack/docker-compose.yml`; delete their volumes when no longer needed | Next session |
| Confirm eagle firmware `LINK_TYPE` = VPI with the container query | Next session |
| Confirm `kubectl` on ubnvme (`kubectl get nodes`) | Next session |
| Open WebUI: disable new sign-ups; set embeddings to Ollama `bge-m3`; test a small model, then `nemotron-3.5-bolt` | Next session |
| Remove the old Open WebUI container on ubnvme (optionally migrate its data first) | After the Kubernetes deployment is confirmed |
| Claude Code on storage-01 (always-on agent) in `tmux`, working in `/datapool/claude` | Optional |
| Pull `qwen4:35b-a3b` and test with 64 GB RAM | After the RAM upgrade |
| eagle: replace the custom `opensm-rail@` unit with `opensm@` + the `-p 5` drop-in (Section 6.4) | Next session |
| Copy eagle `/data` backups to `datapool/backups` | Any time |
| Soft-RoCE (RoCEv2) over 1GbE; first NVIDIA Air topology; BlueField course | Phase 1 of the study plan |
| Buy 2 identical T-FORCE 1 TB SSDs; `zpool attach` to make mirrors (RAID 10) | In a few weeks |
| eagle RAM 32 → 64 GB (prefer 2 × 32 GB); memory test; drain/uncordon | January 2027 |

Closed in rev 1.6: `/etc/hosts` block on storage-01; Grafana Kubernetes dashboards (now installed by the chart); monitoring off the laptop; GPU metrics with DCGM.

Closed in rev 1.7: Ollama reachable from the cluster (management network only); Open WebUI on Kubernetes; public GitHub showcase and profile published.

Closed in rev 1.8: DACs installed, both rails Active, perftest baselines and PCIe analysis; results and Ansible published on GitHub; Ansible baseline and health checks; Alertmanager receivers and 6 lab rules; alerts on the phone through Slack; n8n with AI triage.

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
| 1.8 | 8 Dec 2026 | DACs installed: rail 0 InfiniBand QDR and rail 1 10 GbE Active; IPoIB connected mode; perftest baselines (6.49 Gb/s, 1.52 µs IB, 1.70 µs RoCE) and PCIe 3.0 x1 bottleneck analysis (new Section 7.4); RDMA device names `ibp4s0`/`ibp5s0`; RoCE v1 GID table explained; storage-01 motherboard recorded; new Section 10.10 Ansible (sudo-rs workaround, baseline and health playbooks); new Section 10.11 alerting (6 PrometheusRules, Alertmanager → Slack with secret-file webhook and catch-all route, n8n 2.27.4 with grounded `gemma4` triage); private Slack workspace; node exporter boot-order fix; design decisions, security, operations, troubleshooting items 33–48 and open items updated. Companion: install procedure rev 1.2. |
| 1.9 | 9 Dec 2026 | Incident: stale OpenSM instances from the rev 1.1 "one SM per port" design kept running after port 2 became Ethernet; after an HCA reset they looped on `ERR 5404` and filled both root disks (≈1.6 TB of logs), and storage-01's disk-pressure taint evicted the monitoring and `apps` pods. OpenSM units now run with `-L 100 -e`; one instance per node on rail 0 only; standby SM on eagle at priority 5 documented (Section 6.4); new alert `RootFilesystemFillingUp`; troubleshooting case 12. 10 Dec: loop also seen at shutdown (5.6 GB on eagle), `TimeoutStopSec=10` added to OpenSM units; troubleshooting items 49–52; open item to move eagle to the `opensm@` template. Companion: install procedure rev 1.3. |
| 1.7 | 7 Dec 2026 | Open WebUI moved into Kubernetes on storage-01 (namespace `apps`, local ZFS volume `datapool/openwebui`, NodePort 30080); Ollama bound to the management network with one-model, 8k-context and VRAM-overhead settings; model inventory and GPU fit (incl. Qwen 4 after the RAM upgrade); new section 10.9 GitHub repositories (sanitized public showcase, profile, publishing workflow, commit identity); design decisions, security and NodePorts updated; troubleshooting items 28–32; open items updated. Companion: install procedure rev 1.1. |
