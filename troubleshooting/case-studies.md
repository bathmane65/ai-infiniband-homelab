# Troubleshooting Case Studies

Real incidents from building this lab, written as **Symptom → Investigation → Root cause → Fix → Lesson**. The full incident log (27 entries) is in [`incident-log.md`](incident-log.md).

---

## 1. The ServiceMonitor that Prometheus silently ignored

**Symptom.** NVIDIA DCGM Exporter was deployed with Helm. The pod was `1/1 Running` on the GPU node, but Prometheus had no GPU metrics: the query returned `"result":[]`.

**Investigation.**

1. Network first: from the Prometheus node, `curl http://<pod-ip>:9400/metrics` returned GPU temperature, so cross-node pod networking (Flannel) and the exporter were fine.
2. Prometheus target list: `dcgm targets found: 0`.
3. Was the ServiceMonitor selected? `kubectl get prometheus -o jsonpath='{..serviceMonitorSelector}'` → `{}` (select all), so no label filter was hiding it.
4. Did Prometheus build a scrape pool? `/api/v1/scrape_pools` → **no dcgm pool**, so the operator never turned the ServiceMonitor into config.
5. ServiceMonitor spec: `interval: 15s`, `scrapeTimeout: 25s`.

**Root cause.** A scrape timeout longer than the scrape interval is invalid. The Prometheus Operator **rejects such a ServiceMonitor without any visible error** in the resource. The 15 s interval came from a values override; the chart default (30 s / 25 s) was valid.

**Fix.** `serviceMonitor.interval: 30s` and `helm upgrade`. The scrape pool `serviceMonitor/monitoring/dcgm-exporter/0` appeared within a minute.

**Lesson.** When a ServiceMonitor "does nothing", check in order: selector labels → namespace selector → scrape pool exists → targets → target health. The operator's log is the only place an invalid ServiceMonitor is reported.

---

## 2. ConnectX-3 refusing InfiniBand mode

**Symptom.** On one node, `echo ib > /sys/bus/pci/devices/…/mlx4_port1` failed with `Requested port type for port 1 is not supported on this HCA`. On the other node the same card worked.

**Investigation.**

1. Firmware query with `mstconfig` crashed with a **segmentation fault** (mstflint 4.33 on Ubuntu 26.04 with ConnectX-3).
2. Ran mstflint **4.21 inside an Ubuntu 22.04 container** (`docker run --privileged -v /sys:/sys ubuntu:22.04`): the query worked.
3. Result: `LINK_TYPE_P1 = ETH(2)`, `LINK_TYPE_P2 = ETH(2)`, left over from an earlier RoCE-only experiment.

**Root cause.** The firmware was locked to Ethernet on both ports; the driver cannot override a firmware lock.

**Fix.** `mstconfig set LINK_TYPE_P1=3 LINK_TYPE_P2=3` (VPI, auto-sense) from the container, reboot. The port type is then pinned by the driver (`port_type_array=1,2`) and a systemd unit that waits for the sysfs files before writing them.

**Lesson.** On VPI adapters, check firmware link type before debugging the driver. Old tools in a container are a clean way around a broken distribution package.

---

## 3. A node lost its management address after a reboot

**Symptom.** After a cold boot the GPU node had no `192.168.50.11`; Kubernetes marked it NotReady.

**Investigation.**

1. `ip -br link`: the 1GbE NIC was now `enp6s0`, not `enp5s0`. Adding the HCA had shifted PCI bus numbering.
2. `nmcli con show`: the management profile was bound to the **old interface name**, and NetworkManager had auto-created "Wired connection 1" with DHCP on the renamed NIC.

**Root cause.** Interface names derived from PCI position are not stable when hardware changes; the connection profile depended on that name.

**Fix.** Systemd `.link` files naming interfaces by MAC (`mgmt0`, `rail1`); the management profile bound to the MAC; `no-auto-default=*` so NetworkManager never creates surprise profiles; installer netplan files removed so there is one configuration owner.

**Lesson.** In any multi-NIC server, name interfaces by MAC (or by a property that does not move) before anything depends on them.

---

## 4. A duplicate management IP on a data rail

**Symptom.** `ip -br addr` on the storage node showed `192.168.50.12` on both `mgmt0` and `rail1`.

**Investigation.** `nmcli con show` listed a stale `netplan-enp5s0` profile generated from an old netplan file. After the rename, the old name `enp5s0` now belonged to the HCA's Ethernet port, so the profile attached the management address there.

**Fix.** Deleted the profile, flushed the address (`ip addr flush dev rail1`), removed the netplan source, disabled `systemd-networkd`.

**Lesson.** Two network managers on one host eventually disagree. Pick one (here NetworkManager) and remove the other's configuration.

---

## 5. LLM served on localhost only, then out of GPU memory

**Symptom.** A new Open WebUI pod on the storage node could not list models from Ollama on the GPU node: `curl http://192.168.50.11:11434/api/tags` returned nothing.

**Investigation.** On the GPU node, `ss -ltn | grep 11434` → `127.0.0.1:11434`. No `OLLAMA_HOST` was set in the systemd unit.

**Fix.** Systemd drop-in `Environment="OLLAMA_HOST=192.168.50.11:11434"`: listening on the management network only, never on Wi-Fi.

**Follow-up.** The first chat with a 24 GB model on the 12 GB RTX 3060 failed with `cudaMalloc failed: out of memory` while reserving compute buffers. Fix: `OLLAMA_MAX_LOADED_MODELS=1`, `OLLAMA_CONTEXT_LENGTH=8192`, `OLLAMA_GPU_OVERHEAD=512MB`, and smaller models for interactive use.

**Lesson.** Check the listen address (`ss -ltn`) before the firewall. GPU memory planning includes the KV cache and compute buffers, not only the model file.

---

## 6. Two GPU series where there should be one

**Symptom.** During a GPU load test every DCGM panel showed two "GPU 0" values: one live (62 °C), one stale (38 °C).

**Root cause.** While a pod holds `nvidia.com/gpu`, DCGM Exporter adds `exported_pod` / `exported_namespace` labels. Prometheus treats the labelled and unlabelled metrics as different series.

**Fix.** Aggregate in the queries: `max by (gpu) (DCGM_FI_DEV_GPU_TEMP_CELSIUS{…})`. The pod labels are kept for a separate "Pods using the GPU" table.

**Lesson.** Know which labels an exporter adds dynamically; aggregate away the ones a panel does not need.

---

## 7. RDMA at a fifth of the link speed

**Symptom.** With the DAC cables in, both InfiniBand ports were Active at QDR 4x (40 Gb/s), yet `ib_write_bw` measured 6.49 Gb/s, about a fifth of the expected 25-31 Gb/s.

**Investigation.** Latency was 1.52 µs, normal for QDR, so the link and the subnet manager were healthy. 6.49 Gb/s is the ceiling of one PCIe Gen3 lane. `/sys/bus/pci/devices/<addr>/current_link_width` showed **x1** on both nodes against a card maximum of x8. Running InfiniBand and RoCE at the same time gave 2.46 + 4.10 = 6.56 Gb/s: the two ports share that single lane.

**Root cause.** On this motherboard, every slot except the CPU-attached x16 slot runs PCIe 3.0 x1, and on the GPU node that x16 slot holds the GPU.

**Decision.** Kept as is: the lab exists to learn fabric operations, and every tool behaves the same at x1. An M.2-to-PCIe x4 riser would lift the ceiling to about 25 Gb/s if ever needed.

**Lesson.** When bandwidth is low but latency is normal, look at the host side: PCIe width and speed come before the fabric.

---

## 8. A documented fix that was never applied

**Symptom.** None visible. The first `baseline.yml --check --diff` preview reported a change on the GPU node.

**Root cause.** The Ollama drop-in held only `OLLAMA_HOST`. The memory settings recorded in case 5 as the fix had never reached the file.

**Fix.** Applied through Ansible; a later preview returned `changed=0` on both nodes.

**Lesson.** Documentation is not configuration. A dry-run diff against the documented state finds the gap between what was written down and what is running.

---

## 9. An exporter that lost a race at boot

**Symptom.** After both nodes were restarted, Prometheus showed the storage node's node exporter DOWN: `connection refused`.

**Root cause.** The exporter listens on the management address only. At boot it started before `mgmt0` had that address, failed with `bind: cannot assign requested address`, and systemd did not retry.

**Fix.** A systemd drop-in, managed by `baseline.yml`: `After=network-online.target`, `Restart=on-failure`, `RestartSec=5`. `health.yml` now checks every node exporter directly.

**Lesson.** A service bound to a specific address must wait for that address, or retry until it appears.

---

## 10. Alerts that reached the AI but not the humans

**Symptom.** In the end-to-end test (node exporter stopped on purpose), the AI triage message arrived in Slack, but the red `[FIRING]` message from Alertmanager never came. Alertmanager logged no error.

**Investigation.** No error meant no failed delivery: the Slack receiver was never selected. `amtool config routes test alertname=LabTargetDown` inside the Alertmanager pod returned only `n8n-triage`.

**Root cause.** The n8n route matched every alert with `continue: true`. `continue` only makes Alertmanager evaluate the **sibling** routes; once any child route has matched, the top-level default receiver is not used. The only siblings were the `Watchdog` and `InfoInhibitor` null routes.

**Fix.** A catch-all `slack-lab` route as the last child. `amtool` then returned `n8n-triage,slack-lab`, and a repeat of the test produced the red alert, the AI triage and the green recovery.

**Lesson.** Test routing with `amtool config routes test` before waiting for a real alert. A route tree is code: it needs a test, not only a review.

---

## 11. Grounding a small local model for alert triage

**Goal.** Each alert gets a short "likely cause and three first checks" message from a local LLM (gemma4, about 7 GB, on the lab GPU), so no lab data leaves the house.

**What went wrong, version by version.**
- v1: empty answer. The model "thinks" before answering; the hidden reasoning used the whole token budget. Fix: `think: false`.
- v2: confident but wrong. It described InfiniBand port state 1 as operational (1 is Down) and suggested `ibstat -p 1`.
- v3: after adding reference facts and real service names, the cause and first check were right, but it still proposed `ibstat` for a node-exporter alert, ignoring an instruction not to.
- v5: the prompt builder now passes **only the commands that match the alert type**. Result: three correct checks, most direct first (`systemctl status prometheus-node-exporter`).

**Lesson.** With small models, controlling what goes into the prompt works better than adding instructions. The output is still advice: every message ends with "Verify before acting."

---

## 12. An OpenSM loop that filled two disks

**Symptom.** `df` on eagle showed `/` at 100% with 0 MB free; storage-01 was at 99%. Headlamp then listed the monitoring stack, n8n and Open WebUI as `FailedScheduling`.

**Investigation.** `du -xh --max-depth=1 /` put 754 GB in `/var/log` on eagle, in two folders named after port GUIDs, and 838 GB in one OpenSM log on storage-01. The tail of eagle's log was one line repeated about every 1.5 µs: `umad_receiver: ERR 5404: recv error on MAD sized umad (Input/output error)`. `ibstat` showed port 1 InfiniBand and port 2 **Ethernet**, and port 2's GUID had become MAC-based (`…fffe…`). `ls /etc/systemd/system/*.wants/` found two `opensm-rail@` instances on eagle, enabled on 3 December.

**Root cause.** The instances came from the rev 1.1 design, when both ports were InfiniBand and each had its own SM. The design moved to port 1 InfiniBand / port 2 Ethernet with OpenSM on storage-01, but the old units were never removed. A port-type change resets the whole ConnectX-3; OpenSM's `umad` handle became invalid and the receive thread retried in a tight loop instead of exiting. With no log limit, each error was written to disk. The cause of the 838 GB log on storage-01 was not confirmed: its last lines were normal sweeps, and the same loop after an earlier HCA reset is the likely source.

**Impact.** Both root disks full. On storage-01 the kubelet set `DiskPressure`, tainted the node and evicted every pod pinned there (Prometheus, Grafana, Alertmanager, n8n, Open WebUI).

**Fix.** Stop OpenSM, truncate the logs (`truncate` frees the space even while a file is open), disable the stale units. One instance per node, on rail 0 only, with `-L 100 -e`: storage-01 master at priority 10, eagle standby at priority 5, checked with `sminfo`. The disk-pressure taint cleared after a kubelet restart; the evicted pods were deleted and the replacements came up.

**Follow-up (next day).** A planned reboot of eagle left a 5.6 GB log. The first `ERR 5404` came before the new boot: the loop ran during **shutdown**, after the HCA was torn down and before systemd's 90 s stop timeout killed OpenSM. The boot order was already right (the SM started one second after the pinning service). The real gap: the corrected unit had been given but never written on eagle, so it had no log cap; `pgrep -a opensm` showed it. Fix: the unit rewritten, plus `TimeoutStopSec=10`.

**Lesson.** When a design changes, remove what the old design installed: case 8 showed a documented fix that was never applied, this case a retired design that kept running. Every daemon that can log in a loop needs a size limit, and disk alerts must predict the trend (`predict_linear`), not only fire at a fixed threshold. After a fix, check the running process (`pgrep -a`), not the file you meant to write.
