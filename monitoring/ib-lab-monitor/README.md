# IB Lab Monitor: eagle ↔ storage-01

Runs the InfiniBand test suite every 15 minutes and shows the results in Grafana.

```
storage-01 (10.10.10.2)                    eagle (10.10.10.1)
  always-on test servers  <── IB link ──   ib-tests.timer (every 15 min)
  ib_write_bw   :18515                       └─ ib-tests.sh → /var/lib/ib-tests/ib_tests.prom
  ib_write_bw -b:18516                     ib-tests-exporter  :9105/metrics
  ib_write_lat  :18517                                │
  iperf3        :5201                        Prometheus ──> Grafana dashboard
```

| Test | Metric |
|---|---|
| Link rate / state (`ibstat`) | `ib_port_rate_gbps`, `ib_port_active` |
| RDMA bandwidth, one way / both ways | `ib_rdma_write_bw_gbps{direction="uni"\|"bi"}` |
| RDMA latency (min, typical, avg, p99) | `ib_rdma_write_lat_usec{stat=...}` |
| TCP over IPoIB (`iperf3`, 4 streams) | `ipoib_tcp_bw_gbps`, `ipoib_tcp_retransmits` |
| Ping over IPoIB | `ipoib_ping_rtt_ms` |
| Health | `ib_test_success{test=...}`, `ib_tests_last_run_timestamp_seconds` |

## 1. storage-01 (test servers)

```bash
cd storage-01 && sudo sh install.sh
```

Settings in `/etc/default/ib-perftest` (`IB_DEV=ibp4s0`, `IB_IP=10.10.10.2`).

## 2. eagle (tests, timer, exporter)

```bash
cd eagle && sudo sh install.sh       # also runs the first test and prints the metrics
```

Settings in `/etc/default/ib-tests` (`IB_DEV=ibp5s0`, `PEER_IP=10.10.10.2`).
Change how often it runs: `sudo systemctl edit ib-tests.timer` (`OnUnitActiveSec=`).

## 3. Firewall (only if ufw is active: `sudo ufw status`)

```bash
# storage-01: allow test traffic from eagle over the IB network
sudo ufw allow from 10.10.10.0/24 to any port 18515:18517 proto tcp
sudo ufw allow from 10.10.10.0/24 to any port 5201 proto tcp
# eagle: allow Prometheus to scrape the exporter (use your LAN subnet)
sudo ufw allow from 192.168.0.0/16 to any port 9105 proto tcp
```

## 4. Prometheus

- **Kubernetes (kube-prometheus-stack):** the `ib-lab` job is in [`helm/kps-values.yaml`](../../helm/kps-values.yaml) with the other scrape jobs. Helm replaces lists, so always apply the full files, stacked and pinned as in the [install procedure](../../docs/install-procedure.md) (dry run first):

  ```bash
  helm upgrade kps prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring \
    -f helm/kps-values.yaml -f helm/kps-alerting.yaml --dry-run > /dev/null && echo "dry run OK"
  helm upgrade kps prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring \
    -f helm/kps-values.yaml -f helm/kps-alerting.yaml
  ```
- **Standalone Prometheus:** merge `prometheus/standalone-scrape.yml` into `prometheus.yml` and restart Prometheus.

Check: Prometheus → Status → Targets → `ib-lab` is **UP**.

## 5. Grafana

Dashboards → New → Import → upload `grafana/ib-lab-dashboard.json` → pick your Prometheus data source.

## Troubleshooting

```bash
sudo systemctl start ib-tests.service && journalctl -u ib-tests.service -n 30   # eagle
cat /var/lib/ib-tests/ib_tests.prom                                              # eagle
systemctl status ib-perftest-bw ib-perftest-bibw ib-perftest-lat iperf3-ib       # storage-01
```

A test showing `ib_test_success 0`: its server on storage-01 is down, the firewall blocks it, or the device name changed (`ibstat -l`).

Note: each run fills the link for about 40 seconds. Don't run it more often than every 5 minutes if storage-01 also serves data over IB.
