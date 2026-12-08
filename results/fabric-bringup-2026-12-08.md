# Fabric bring-up and RDMA baselines (December 8, 2026)

First traffic on both rails after the QSFP DAC cables were installed: port 1 to port 1 (InfiniBand), port 2 to port 2 (Ethernet).

## Results

| Test | Result |
| :--- | :--- |
| Rail 0 InfiniBand link | Active, QDR 4x (40 Gb/s), LID 1 ↔ 2 via OpenSM |
| Rail 1 Ethernet link | Active, 10 GbE, MTU 9000 verified end to end |
| IPoIB | Connected mode, MTU 65520, 0.12 ms ping |
| RDMA write, InfiniBand | 6.49 Gb/s (PCIe Gen3 x1 limit), latency 1.52 µs avg |
| RDMA write, RoCE v1 | 6.49 Gb/s, latency 1.70 µs avg, 99.9% 5.13 µs |
| Both rails together | 2.46 + 4.10 = 6.56 Gb/s: shared PCIe lane confirmed |
| Root cause | Both cards in PCIe 3.0 x1 slots (B650 EAGLE AX); the only x16 slot on the GPU node holds the GPU |

## InfiniBand versus RoCE on the same card

| Field | InfiniBand (port 1) | RoCE (port 2) |
| :--- | :--- | :--- |
| Addressing | LIDs assigned by OpenSM | GID index 1 (IPv4-mapped `::ffff:10.10.20.x`), no LIDs |
| Connection setup | TCP socket exchange | `rdma_cm` (resolves the peer by IP) |
| Latency, average | 1.52 µs | 1.70 µs |
| Latency, 99.9th percentile | 2.24 µs | 5.13 µs |
| Flow control | Credit-based, lossless by design | Lossy Ethernet; a switched fabric needs PFC/ECN |

ConnectX-3 (non-Pro) exposes RoCE v1 GIDs only. RoCE v2 (UDP 4791, routable) needs ConnectX-3 Pro or ConnectX-4 and later.

## How the bottleneck was isolated

1. Latency was normal for QDR (1.5 µs), so the link itself was healthy.
2. Bandwidth matched one PCIe Gen3 lane (~7.9 Gb/s raw), not QDR (32 Gb/s data).
3. `/sys/bus/pci/devices/<addr>/current_link_width` showed **x1** on both nodes, against a card maximum of x8.
4. Running both rails at once gave the same total as one rail, so the two ports share that single lane.
5. The motherboard manual confirms that all three secondary slots run PCIe 3.0 x1; the only x16 slot on the GPU node holds the RTX 3060.

The x1 slots cap peak bandwidth only. OpenSM, IPoIB, RDMA, RoCE and every diagnostic tool behave as on a full-width slot.

## Commands

```bash
ibstat                                                   # port state, rate, link layer
cat /sys/class/infiniband/<dev>/ports/2/gids/1           # RoCE GID
cat /sys/class/infiniband/<dev>/ports/2/gid_attrs/types/1
ping -M do -s 8972 10.10.20.1                            # jumbo frames, no fragmentation
ib_write_bw -d <dev> -i 1 -F --report_gbits [peer]       # RDMA bandwidth, InfiniBand
ib_write_lat -d <dev> -i 2 -R -F [peer]                  # RDMA latency, RoCE via rdma_cm
cat /sys/bus/pci/devices/<addr>/current_link_width       # PCIe lanes in use
```

On Ubuntu the RDMA device is renamed after its network interface (`ibp4s0`, `ibp5s0`), so `-d` takes that name rather than `mlx4_0`.
