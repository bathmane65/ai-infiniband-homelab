# Incident Log

Every issue met while building the lab, in order. Selected cases are written up in [`case-studies.md`](case-studies.md).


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
| 28 | Ansible `-K` timed out: `Timed out waiting for become success or become password prompt` | Ubuntu's default sudo is sudo-rs, which wraps Ansible's password prompt in its own | `become_exe = sudo.ws` (classic sudo, still installed) in `ansible.cfg` |
| 29 | First baseline preview wanted to rewrite every `/etc/hosts` lab line | Spacing differed per node (column 16 vs 17); content was correct | Per-node `hosts_col` variable; preview then reported `ok` |
| 30 | Ollama drop-in held only `OLLAMA_HOST` | The documented GPU-memory settings (case 5) had never been written to the file | Applied by `baseline.yml`; drift is now caught by every preview |
| 31 | storage-01 node exporter DOWN after a reboot (`bind: cannot assign requested address`) | Bound to the management IP before `mgmt0` had it; no retry | Drop-in `After=network-online.target`, `Restart=on-failure`; health check added |
| 32 | RDMA write 6.49 Gb/s on a QDR link | Both ConnectX-3 cards in PCIe 3.0 x1 slots | Documented (case 7); the GPU node's only x16 slot holds the GPU |
| 33 | RoCE GID table lists v1 entries only | ConnectX-3 (non-Pro) supports RoCE v1 in hardware | v1 works back to back; RoCE v2 needs ConnectX-3 Pro / ConnectX-4+ |
| 34 | `kubectl exec -l …` → `unknown shorthand flag: 'l'` | `kubectl exec` does not take a label selector | Use the pod name or `deploy/<name>` |
| 35 | Rule and route checks showed old state right after an apply | The operator and config reloader take more than 45 s | Wait and re-check; compare with `/etc/alertmanager/config_out/alertmanager.env.yaml` |
| 36 | Slack webhook URL visible in a screenshot | The app page shows the full URL in a sample `curl` | Webhook deleted and re-added (new URL), stored with `read -s` |
| 37 | n8n production webhook `404 … not registered` | Workflow saved but not published; a browser sends `GET` to a `POST` webhook | Publish confirmed in its version dialog; test with `curl -X POST` |
| 38 | `/invite @Lab Assistant` posted as plain text | Typed without the leading `/` | Channel → *Add agents and apps to this channel* |
| 39 | AI triage message empty | The model "thinks" by default; the reasoning used the token budget | `think: false`, `num_predict: 400` |
| 40 | AI triage stated InfiniBand state 1 = "operational", wrong `ibstat` syntax, wrong unit name | Small model answering from memory | Lab facts and per-alert command lists in the prompt (grounding) |
| 41 | Real alerts reached n8n but not the direct Slack receiver | Once a child route matches, the top-level receiver is not used | Catch-all Slack route at the end; checked with `amtool config routes test` |
| 42 | n8n footer link kept appearing | The option *Include Link to Workflow* is on by default when added | Switched off, workflow re-published |
| 43 | Python one-liners failed with `SyntaxError: unexpected character after line continuation character` | Escaped quotes inside an f-string in a shell one-liner | Quoted heredoc (`python3 - <<'EOF'`) |
| 44 | eagle and storage-01 root disks 100% / 99% full; ≈1.6 TB in `/var/log/opensm*` | eagle still ran two OpenSM units (`opensm-rail@`, one per port) left from the rev 1.1 "one SM per port" design. Port 2 is now Ethernet; after the HCA reset that comes with a port-type change, OpenSM looped on `umad_receiver: ERR 5404 … (Input/output error)` without exiting, and no log limit was set | Stopped OpenSM, truncated the logs, disabled the stale units; one instance per node on rail 0 with `-L 100 -e` (storage-01 master `-p 10`, eagle standby `-p 5`) ([case 12](case-studies.md#12-an-opensm-loop-that-filled-two-disks)) |
| 45 | Headlamp: n8n, Open WebUI and the monitoring stack `FailedScheduling` (`untolerated taint`) | Full root disk on storage-01 → kubelet `DiskPressure` → taint `node.kubernetes.io/disk-pressure:NoSchedule` and evictions; the pods are pinned to storage-01 | Freed the disk; the taint clears about 5 minutes after the last pressure (`systemctl restart kubelet` re-checks at once); deleted the evicted pods with `--field-selector=status.phase=Failed` |
| 46 | `systemctl disable 'opensm*'` → `Unit opensm\x2a.service does not exist` | `disable` and `enable` do not accept glob patterns (only `stop`/`status` on loaded units do) | List with `systemctl list-unit-files \| grep opensm` and `ls /etc/systemd/system/*.wants/`, then name each instance |
| 47 | eagle OpenSM log 5.6 GB after a reboot (port Active, SM in STANDBY) | The loop ran during **shutdown**: the HCA was torn down while OpenSM was running, and it looped until systemd's 90 s stop timeout; the corrected unit had never been written on eagle, so there was no `-L 100` | Unit rewritten with `-L 100 -e`, `TimeoutStopSec=10`, `After=… mlx4-port-types.service`; `pgrep -a opensm` shows the flags |
