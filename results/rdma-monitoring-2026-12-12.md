# Automated RDMA tests and a TCP vs RDMA comparison (December 12, 2026)

Follow-up to the [fabric bring-up baselines](fabric-bringup-2026-12-08.md). The rail 0 tests now run on their own every 15 minutes ([monitoring/ib-lab-monitor](../monitoring/ib-lab-monitor)), feed Prometheus and a Grafana dashboard, and publish numbers only to [primekpi.io](https://primekpi.io/#rdma).

## Results, rail 0 (InfiniBand QDR, eagle → storage-01)

| Test | Tool | Result |
| :--- | :--- | :--- |
| RDMA write, one way | `ib_write_bw --report_gbits` | **6.49 Gb/s** (same as Dec 8) |
| RDMA write, both directions | `ib_write_bw -b` | **11.90–11.97 Gb/s** total |
| TCP over IPoIB, 4 streams | `iperf3 -P 4` | **6.25 Gb/s**, 0 retransmits |
| RDMA write latency, one way, 2 B | `ib_write_lat` | **1.53 µs** avg · 1.68 µs at 99% · σ 0.06 µs |
| ICMP over IPoIB, round trip | `ping -c 20` | **127 µs** avg (≈63 µs one way) |

## What the new numbers add

- **TCP reaches the same ceiling as RDMA (6.25 vs 6.49 Gb/s).** With one PCIe lane, bandwidth cannot show the benefit of RDMA: both are capped by the bus (see [case 7](../troubleshooting/case-studies.md#7-rdma-at-a-fifth-of-the-link-speed)).
- **Latency does show it: about 40× lower** with RDMA (1.53 µs one way) than through the kernel's TCP/IP stack on the same link (≈63 µs). The spread is tight, σ 0.06 µs.
- **Full duplex works on one lane:** about 11.9 Gb/s with both directions loaded, a little under 2 × 6.49 because acknowledgements share the lane. This differs from the Dec 8 two-rail test, where two ports competed for the *same* direction of the lane (6.56 Gb/s total).

## Slot check (December 12)

`lspci -vv` on both nodes: `LnkCap: 8GT/s, Width x8` and `LnkSta: 8GT/s, Width x1 (downgraded)`. `dmidecode -t slot` lists a free "PCIE3 x4" slot, but the B650 EAGLE AX manual shows only PCIEX16 plus three x1 slots: the SMBIOS table is generic. Options considered:

| Option | Lanes | Verdict |
| :--- | :--- | :--- |
| storage-01 card to PCIEX16 (free, no GPU there) | x8 | Ready when the other end can follow |
| eagle: M.2-to-PCIe x4 riser (free M.2 slot sits under the GPU) | x4 | Possible but cramped; not worth it for a learning lab |
| Next node on a board with two CPU-wired x8 slots | x8 | Planned; pairs with storage-01's PCIEX16 for a full-rate link |

Decision: keep x1. The lab's goal is the RDMA stack and its operation, and latency is unaffected.

## Automation

| Piece | Where | What |
| :--- | :--- | :--- |
| Test servers | storage-01, systemd | `ib_write_bw` (18515), `ib_write_bw -b` (18516), `ib_write_lat` (18517), `iperf3` on the IPoIB address |
| Test client | eagle, `ib-tests.timer` | Every 15 min: link state, the four tests, ping; writes Prometheus text format |
| Exporter | eagle, `:9105/metrics` | Scraped by kube-prometheus-stack (`ib-lab` job in `helm/kps-values.yaml`) |
| Dashboard | Grafana | `monitoring/ib-lab-monitor/grafana/ib-lab-dashboard.json` |
| Public KPIs | eagle → web node | `home_push.py ib` over the forced-command SSH account; no device names or addresses leave the lab |
