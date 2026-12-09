# Alerting and AI triage

```
Prometheus rules ──► Alertmanager ──┬──► Slack #lab-alerts             (direct path: works even if n8n is down)
 (lab-alerts.yaml)    (kps-alerting) │      [FIRING] red / [RESOLVED] green "Recovered"
                                     └──► n8n webhook ──► local LLM (gemma4, Ollama on the GPU node) ──► Slack
                                          (n8n.yaml)       grounded prompt, think:false                  "AI triage: <alert>"
```

| File | What it is |
| :--- | :--- |
| [`lab-alerts.yaml`](lab-alerts.yaml) | PrometheusRule with 6 lab alerts: target down, InfiniBand port not Active, GPU > 80 °C, root fs > 85 %, ZFS pool > 80 %, ZFS pool not online |
| [`../helm/kps-alerting.yaml`](../helm/kps-alerting.yaml) | kube-prometheus-stack values for Alertmanager: Slack receiver (webhook URL read from a mounted secret file), n8n webhook receiver, routes, inhibit rules, firing/resolved templates |
| [`../kubernetes/n8n.yaml`](../kubernetes/n8n.yaml) | n8n (pinned version) on a local ZFS volume, encryption key from a secret |
| [`n8n-lab-alert-triage.json`](n8n-lab-alert-triage.json) | n8n workflow export (no credentials): webhook → prompt builder → Ollama → Slack |

## Design points

- **Alerts never depend on the automation layer.** Alertmanager posts to Slack directly; n8n is a second, optional path.
- **Routing:** the n8n route matches every alert with `continue: true`, followed by a **catch-all Slack route**. Without the catch-all, real alerts reached n8n only: once a child route matches, Alertmanager no longer uses the top-level receiver. Verified with `amtool config routes test`.
- **Secrets stay out of files:** the Slack webhook URL lives in a Kubernetes secret mounted as a file (`api_url_file`); the Slack bot token is stored only in n8n's encrypted credential store.
- **Grounding a small local model:** the prompt builder gives the model the lab context and only the commands relevant to the alert type. Iterations on 8 December 2026:

| Version | Result |
| :--- | :--- |
| v1 | Empty answer: the model's hidden "thinking" used the whole token budget (fixed with `think: false`) |
| v2 | Stated InfiniBand port state 1 as "operational" (it is Down); wrong `ibstat` syntax |
| v3 | Correct service name after adding reference facts, but still suggested `ibstat` for a node-exporter alert |
| v5 | Per-alert command lists: three correct checks, most direct first |

Lesson: with a small model, narrowing the input works better than adding instructions. Every message ends with "Verify before acting."
