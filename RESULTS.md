# RDMA link results: eagle ↔ storage-01

Measured 2026-12-12. The same tests now run automatically every 15 minutes (see [monitoring/ib-lab-monitor](monitoring/ib-lab-monitor)); live values are on [primekpi.io](https://primekpi.io/#rdma).

## Setup

| | eagle | storage-01 |
|---|---|---|
| Board | Gigabyte B650 EAGLE AX | Gigabyte B650 EAGLE AX |
| HCA | Mellanox ConnectX-3 VPI (MT27500), PCIe 3.0 x8 card | same |
| Slot | x16-size slot wired x1 (PCIEX1_x) | x16-size slot wired x1 (PCIEX1_3) |
| Negotiated PCIe link | `Speed 8GT/s, Width x1 (downgraded)` | same |
| RDMA device / IPoIB | `ibp5s0` · 10.10.10.1 | `ibp4s0` · 10.10.10.2 (NetworkManager profile `ib-rail0`) |
| Port 1 | InfiniBand, Active, **40 Gb/s (QDR)** | same |
| Port 2 | Active, 10 Gb/s (Ethernet mode, RoCE) | 10.10.20.2 |

Cabling: two 3 m DAC cables back to back, no switch. OS: Ubuntu 26.04, kernel 7.0.

## Results

| Test | Tool | Result |
|---|---|---|
| RDMA write bandwidth, one way | `ib_write_bw --report_gbits` | **6.49 Gb/s** |
| RDMA write bandwidth, both ways | `ib_write_bw -b` | **11.90–11.97 Gb/s** total |
| TCP over IPoIB, 4 streams | `iperf3 -P 4` | **6.25 Gb/s**, 0 retransmits |
| RDMA write latency, one way (2 B) | `ib_write_lat` | **1.53 µs** avg · 1.52 typical · 1.68 at 99% · σ 0.06 µs |
| ICMP over IPoIB, round trip | `ping -c 20` | **127 µs** avg (about 63 µs one way) |

## Analysis

**Bandwidth is capped by PCIe, not by InfiniBand.** PCIe 3.0 runs 8 GT/s per lane with 128b/130b encoding, so one lane carries about 7.9 Gb/s raw per direction. After TLP/DLLP overhead about 6.5 Gb/s remains, which is exactly what RDMA and TCP both reach. The 40 Gb/s QDR link is never the limit. Because both protocols hit the same ceiling, TCP looks almost as fast as RDMA here; on a full x8 slot RDMA would pull ahead on bandwidth and CPU use.

**Latency is not capped.** RDMA bypasses the kernel network stack: 1.53 µs one way against about 63 µs for the same path through TCP/IP, **about 40× lower**, with a very tight spread. This is the property AI training clusters rely on, where thousands of GPUs exchange small messages.

**Full duplex works:** both directions together reach about 11.9 Gb/s, slightly below 2 × 6.49 because acknowledgements share the same single lane.

## Lessons

- Check `lspci -vv | grep LnkSta` first: `Width x1 (downgraded)` explains low bandwidth before any cable or driver checks.
- `dmidecode -t slot` reported a free "PCIE3 x4" slot that does not exist on this board; the manual lists PCIEX16 plus three x1 slots. Trust the manual and `LnkSta` over the SMBIOS table.
- On storage-01 the CPU-wired PCIEX16 slot is free (no GPU), which would give the card its full x8. On eagle the GPU uses it, so more lanes would need an M.2-to-PCIe x4 riser under the GPU. Decision: keep x1 for learning; the next lab node will use a board with two CPU-wired x8 slots (e.g. B850 AI TOP), pairing x8 with storage-01's x16 slot.
- Moving a card renames its interface (`ibpXs0` comes from the PCI address): update the NetworkManager profile's `connection.interface-name` only after the move.

## Next

- RoCEv2 on port 2 (10.10.20.0/24): same tests, compare with InfiniBand.
- Measure CPU use during `iperf3` vs `ib_write_bw` to show the kernel-bypass saving.
- Repeat on a full x8 link once the next node is in place.
