# AI & InfiniBand Home Lab

[![lint](https://github.com/bathmane65/ai-infiniband-homelab/actions/workflows/lint.yml/badge.svg)](https://github.com/bathmane65/ai-infiniband-homelab/actions/workflows/lint.yml)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.37-326CE5?logo=kubernetes&logoColor=white)
![NVIDIA](https://img.shields.io/badge/NVIDIA-DCGM%20%7C%20CUDA-76B900?logo=nvidia&logoColor=white)
![InfiniBand](https://img.shields.io/badge/InfiniBand-QDR%20%2B%20RoCE-0B3D6B)
![License](https://img.shields.io/badge/license-MIT-lightgrey)

A two-node **GPU Kubernetes cluster** with a **dual-rail InfiniBand / RoCE fabric**, **ZFS storage** and **NVIDIA DCGM monitoring**, built and documented end to end as hands-on preparation for the **NVIDIA-Certified Professional: AI Networking (NCP-AIN)** exam.

Built by **Athman Benhamena**, data-center infrastructure engineer (25+ years across enterprise storage, SAN fabrics, Unix/Linux and cloud), now focused on AI infrastructure networking.

---

## Architecture

```mermaid
flowchart LR
    W["Home Wi-Fi router<br/>Internet only - default route"]
    TS(("Tailscale<br/>remote access"))

    subgraph MGMT["Management / Kubernetes - 1GbE switch - 192.168.50.0/24, no gateway"]
        S["storage-01<br/>control plane - OpenSM<br/>ZFS + NFS - monitoring"]
        E["eagle<br/>GPU worker<br/>RTX 3060 12 GB"]
        L["ubnvme<br/>admin laptop"]
    end

    S ===|"Rail 0 - InfiniBand QDR 40 Gb/s - IPoIB 10.10.10.0/24"| E
    S ===|"Rail 1 - Ethernet 10GbE - RoCE 10.10.20.0/24"| E
    W -.- S
    W -.- E
    W -.- L
    TS -.->|"subnet route"| S
```

**Design rule: every network has exactly one job.** Wi-Fi carries Internet traffic only; the 1GbE switch carries management and Kubernetes; the two direct-attach QSFP rails are a lab fabric where InfiniBand and RoCE can be broken and repaired without taking the cluster down.

## Hardware

| Node | Role | Key hardware |
| :--- | :--- | :--- |
| `storage-01` | Kubernetes control plane, OpenSM, ZFS/NFS server, monitoring stack | 12 threads, 30 GiB RAM, 2 × 1 TB SATA SSD (ZFS), ConnectX-3 VPI |
| `eagle` | GPU worker, local LLM inference | Ryzen 5 9600X, 32 GB DDR5, RTX 3060 12 GB, 2 × 1 TB NVMe, ConnectX-3 VPI |
| `ubnvme` | Admin station (not a cluster node) | Ryzen 7 7730U laptop, 40 GB RAM |
| Fabric | Dual rail, switchless | 2 × Mellanox ConnectX-3 VPI `MCX354A-QCBT`, 2 × QSFP DAC |

## Skills demonstrated

| Area | What was built |
| :--- | :--- |
| **InfiniBand** | ConnectX-3 VPI port typing (firmware + driver + systemd), OpenSM bound per port GUID, IPoIB connected mode (MTU 65520), perftest |
| **RDMA / RoCE** | Mixed-mode HCA (port 1 IB, port 2 Ethernet), RoCE v1 in hardware, Soft-RoCE (RoCE v2), jumbo frames, PFC |
| **Kubernetes** | kubeadm v1.37, containerd, Flannel pinned to the management NIC, NodePorts restricted to one subnet, Headlamp UI |
| **NVIDIA GPU stack** | Driver, NVIDIA Container Toolkit (CDI), device plugin with node selection, DCGM Exporter with pod-level GPU attribution |
| **Storage** | ZFS (zstd, autotrim, datasets), NFS exports, NFS CSI driver as default StorageClass, local PVs on ZFS for stateful services |
| **Observability** | kube-prometheus-stack (Prometheus Operator, ServiceMonitors, Alertmanager), host exporters (ZFS, NFS, InfiniBand counters), custom Grafana dashboards, 6 lab alert rules routed to Slack |
| **AIOps** | n8n workflow: Alertmanager webhook → local LLM (gemma4 on Ollama) grounded with per-alert commands → Slack triage message |
| **Linux networking** | MAC-based interface naming, single configuration owner (NetworkManager), default-route discipline across four networks |
| **Remote access** | Tailscale (WireGuard) subnet router, no inbound ports on the home router |
| **AI workloads** | Ollama on the GPU node, Open WebUI on Kubernetes with persistent storage, RAG embeddings on the GPU |
| **Operations** | Full rebuild procedure, acceptance checks, incident log, documented design decisions |
| **Automation** | Ansible control node; idempotent baseline playbook previewed with `--check --diff`; 23-check health playbook with a report and a failing exit status |

## Screenshots

| GPU load test (DCGM) | Cluster workloads (Headlamp) |
| :---: | :---: |
| ![DCGM dashboard](images/dcgm-dashboard.png) | ![Headlamp pods](images/headlamp-pods.png) |

## Repository layout

| Path | Content |
| :--- | :--- |
| [`docs/architecture.md`](docs/architecture.md) | Architecture, design decisions, as-built configuration, operations, certification plan |
| [`docs/install-procedure.md`](docs/install-procedure.md) | Bare metal to monitored GPU cluster in 15 phases, with checks after every step |
| [`troubleshooting/case-studies.md`](troubleshooting/case-studies.md) | Selected incidents: symptom, investigation, root cause, fix, lesson |
| [`troubleshooting/incident-log.md`](troubleshooting/incident-log.md) | All 47 issues met during the build |
| [`kubernetes/`](kubernetes) | StorageClasses, local PVs on ZFS, Open WebUI deployment |
| [`helm/`](helm) | Values for kube-prometheus-stack and DCGM Exporter |
| [`grafana/`](grafana) | DCGM GPU dashboard (11 panels, pod attribution) and GPU telemetry dashboard |
| [`alerting/`](alerting) | Alert rules, n8n triage workflow and design notes (Alertmanager values in `helm/`, n8n manifest in `kubernetes/`) |
| [`results/`](results) | Fabric bring-up and RDMA baselines: InfiniBand vs RoCE, PCIe bottleneck analysis |
| [`monitoring/ib-lab-monitor/`](monitoring/ib-lab-monitor) | Automated RDMA tests every 15 min (perftest, iperf3, ping) → Prometheus exporter → Grafana dashboard and public KPIs |
| [`automation/ansible/`](automation/ansible) | Inventory, `baseline.yml` (configuration as code), `health.yml` (acceptance checks) |
| [`fabric/`](fabric) | mlx4 driver options, port-type pinning unit, OpenSM unit, interface naming, NetworkManager profiles, [`show_gids`](fabric/show_gids) (GID table without OFED) |

## Highlights from the troubleshooting log

- **A ServiceMonitor the Prometheus Operator silently skipped**: scrape timeout longer than the interval. Found by walking selector → scrape pool → target. ([case 1](troubleshooting/case-studies.md#1-the-servicemonitor-that-prometheus-silently-ignored))
- **ConnectX-3 firmware locked to Ethernet**, while the distribution's firmware tool crashed: solved with an older `mstflint` in a container. ([case 2](troubleshooting/case-studies.md#2-connectx-3-refusing-infiniband-mode))
- **A node that lost its IP after a reboot** because adding a card renamed its NIC: solved with MAC-based naming. ([case 3](troubleshooting/case-studies.md#3-a-node-lost-its-management-address-after-a-reboot))

- **RDMA at 6.5 Gb/s on a 40 Gb/s QDR link**: normal latency ruled out the fabric; `/sys` showed both HCAs at PCIe x1, and loading both rails at once proved they share one lane. ([case 7](troubleshooting/case-studies.md#7-rdma-at-a-fifth-of-the-link-speed))

- **An OpenSM loop that filled two root disks** (≈1.6 TB of logs): units left from a retired design kept running after a port-type change; fixed with one SM per node on rail 0 and a log limit. ([case 12](troubleshooting/case-studies.md#12-an-opensm-loop-that-filled-two-disks))

- **Alerts that reached the AI but not the humans**: Alertmanager stops using its top-level receiver once any child route matches; a catch-all route fixed it, proven with `amtool config routes test`. ([case 10](troubleshooting/case-studies.md#10-alerts-that-reached-the-ai-but-not-the-humans))

## Roadmap

- [x] Host networking with stable names and one default route
- [x] ConnectX-3 VPI split: port 1 InfiniBand, port 2 Ethernet; OpenSM per port GUID
- [x] Kubernetes v1.37 with GPU scheduling
- [x] ZFS + NFS storage, CSI driver, local PVs
- [x] kube-prometheus-stack + DCGM Exporter + Grafana dashboards
- [x] Tailscale remote access; Open WebUI on Kubernetes
- [x] InfiniBand and RoCE link bring-up, perftest baselines ([results](results/fabric-bringup-2026-12-08.md))
- [x] Ansible: idempotent baseline, drift detection, 23 automated health checks ([automation/ansible](automation/ansible))
- [x] Automated RDMA link tests with Prometheus, Grafana and live public KPIs on [primekpi.io](https://primekpi.io/#rdma) ([results](results/rdma-monitoring-2026-12-12.md))
- [ ] NFS over RDMA and an `nfs-rdma` StorageClass
- [ ] RDMA for pods: RDMA shared device plugin, Multus, IPoIB CNI
- [x] Alertmanager notifications to Slack and AI alert triage with n8n and a local LLM ([alerting](alerting))
- [ ] Host firewalls
- [ ] NVIDIA Air: Cumulus Linux / NVUE, Spectrum RoCE QoS
- [ ] ZFS mirrors (RAID 10)

## Certification coverage (NCP-AIN)

| Exam domain | Weight | Practised here |
| :--- | :---: | :--- |
| InfiniBand networking | 30% | Rail 0: SM, LIDs/GUIDs, IPoIB, MTU, link bring-up |
| Spectrum networking | 30% | NVIDIA Air (Cumulus/NVUE); rail 1 for host-side RoCE |
| Troubleshooting tools | 20% | `ibstat`, `ibnetdiscover`, `perfquery`, `ibdiagnet`, perftest, fault drills |
| Automation & configuration | 10% | Ansible playbooks, scripts, Helm, declarative manifests |
| Kubernetes integration | 5% | GPU scheduling, DCGM, RDMA device plugin (next) |
| AI data-center design | 5% | This documentation |

## License

[MIT](LICENSE). Configuration files may be reused freely. Addresses, MACs and GUIDs in this repository are examples.
