# Home lab automation (Ansible)

Control node: **storage-01**. Managed nodes: `storage-01` (local) and `eagle` (SSH, `192.168.50.11`).

| Playbook | What it does | sudo | Changes anything |
| :--- | :--- | :---: | :---: |
| `playbooks/health.yml` | Acceptance checks from the install procedure; PASS/FAIL per check; report in `reports/` | no | no |
| `playbooks/baseline.yml` | Common configuration as code: `/etc/hosts`, diagnostic packages, NetworkManager, Kubernetes kernel settings, mlx4 port types, Ollama settings (eagle), node exporter address (storage-01) | yes (`-K`) | only what differs |

## Daily use

```bash
cd ~/ansible
ansible-playbook playbooks/health.yml                     # read-only check, any time
ansible-playbook playbooks/baseline.yml -K --check --diff # preview: shows differences, changes nothing
ansible-playbook playbooks/baseline.yml -K                # apply
```

`-K` asks for your sudo password once per run. On the built lab, `baseline.yml` should report `changed=0`: every `changed` item is a drift from the documented configuration.

## Layout

```
ansible.cfg
inventory/hosts.yml            groups: lab, gpu (eagle), control_plane (storage-01)
inventory/host_vars/*.yml      per-node addresses, interfaces, HCA PCI address
playbooks/vars/lab.yml         lab host names, packages, thresholds
playbooks/health.yml
playbooks/baseline.yml
reports/                       health reports (one file per run)
```

## Notes

- **sudo-rs (Ubuntu 25.10+):** the default `sudo` is sudo-rs, which wraps Ansible's password prompt and makes `-K` time out ("Timed out waiting for become success or become password prompt"). `ansible.cfg` sets `become_exe = sudo.ws` (classic sudo, still installed). Your own terminal keeps using sudo-rs.
- **/etc/hosts alignment:** `hosts_col` in each node's host_vars matches the column used in that node's hand-made file (storage-01 17, eagle 16), so the playbook reports `ok` instead of rewriting spacing.
- **reports/** holds Tailscale IPs and account names: it is git-ignored and never published.
