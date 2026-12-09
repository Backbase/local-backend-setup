# Local service + remote Kubernetes DEV

Run **one custom** Backbase service on your laptop against a remote BaaS DEV cluster (`kubectl port-forward`), instead of starting the full [Docker Compose](../docker-compose) stack.

Reference service: [baas-devops-bootcamp/exchange-integration](https://github.com/baas-devops-bootcamp/exchange-integration) (README section *Run locally against Bootcamp DEV*).

---

## What is supported

| # | Service type | Status |
|---|---|---|
| 1 | OOTB product services | **Out of scope** — use Docker Compose or deployed DEV |
| 2 | Custom integration via **bank-api-proxy** (or similar) on k8s — no direct Core Bank from the app | **Tested** — port-forward the proxy like any other dep |
| 3 | Custom integration with **direct Core Bank API**, reachable from the laptop (e.g. Backbase VPN) | **Tested** — only BB platform deps need port-forward |
| 4 | Custom integration with **direct Core Bank API**, reachable **only from k8s** (not from laptop) | **Not solved yet** — needs an in-cluster proxy/tunnel pattern |
| 5 | Custom service with a **database** (e.g. retail onboarding) — local Liquibase DB or remote env DB | **Tested** — `--db local` or `--db remote` |
| 6 | Custom integration / custom service (e.g. retail) with **Azure Service Bus** (or other MQ) | **Not tested yet** — intent is to reuse the **same** DEV Service Bus from the laptop via connection string / config in `application-local` (no local MQ). Similar idea to remote DB; wire-up and validation still TBD. |

Targets custom services in `baas-devops-*` orgs (and similar), not OOTB product stacks.

---

## Install the skill (once)

```bash
cd local-backend-setup/development/remote-k8s
./install.sh
```

Installs for **Cursor** and **Claude Code**, and adds `baas-local-dev` to `~/bin`.

Needs: Java, Maven, `kubectl`, `az`, `kubelogin`, `yq`, `curl` (Docker only if you use a local DB).

Also set corporate proxy for AKS / Identity, and keep localhost off the proxy:

```bash
export http_proxy=http://webproxy.infra.backbase.cloud:8888
export https_proxy=http://webproxy.infra.backbase.cloud:8888
export no_proxy=localhost,127.0.0.1
```

Kubeconfig expected at `~/.kube/<runtime>/dev` (e.g. `~/.kube/bootcamp/dev`). Maven profile `-Pbaas-<runtime>` in `~/.m2/settings.xml`.

---

## Use with AI (prompt)

1. Open your **custom service** repo in Cursor or Claude.  
2. Paste:

```text
Use the baas-local-remote-k8s skill to set up my service and run it locally
against the DEV environment from my Kubernetes cluster.
```

The agent auto-checks prerequisites (`baas-local-dev doctor`), detects which BaaS org/cluster from **this** git repo, scaffolds `local-remote-k8s/` + `application-local` + Postman, port-forwards DEV deps, and runs with profile `local`. It only asks you if something is missing.

---

## Use with CLI (optional)

```bash
cd /path/to/your-service
baas-local-dev doctor
baas-local-dev setup --db none \
  --services access-control,token-converter,edge
# DB: --db local --db-engine mssql   or   --db remote

./local-remote-k8s/start-port-forwards.sh
baas-local-dev db start    # if needed
./local-remote-k8s/run-local.sh
```

Org is detected from the git remote (`baas-devops-bootcamp` → `bootcamp` → `~/.kube/bootcamp/dev`). Preview with `baas-local-dev detect`.

---

## What setup creates (in the service repo)

Same shape as exchange-integration:

```text
local-remote-k8s/profile.yaml
local-remote-k8s/start-port-forwards.sh | stop-port-forwards.sh | run-local.sh
src/main/resources/application-local.yaml
postman/*-remote-k8s.postman_collection.json
postman/*-dev-local.postman_environment.json
```

Typical test flow: Identity → token-converter `/convert` → call local API with the internal JWT. Do not commit `local-remote-k8s/.local/` or `.state/`.

---

## Notes

- **Type 4 gap:** if Core Bank is only reachable from the cluster, prefer a bank proxy on k8s (type 2) or keep that path in DEV until a tunnel/proxy solution exists.  
- **Type 6 (MQ / Azure Service Bus):** not validated yet. Expected approach: point local profile at the **same** DEV Service Bus (connection string / namespace from env secrets — never commit). We have exercised remote/local **database** (type 5); MQ reuse from local still needs a proof run.  
- Share with a colleague: they clone this repo (or this folder), run `./install.sh`, then use the prompt above in their service.  
- Agent details live in `SKILL.md` (required for Cursor/Claude after install). Humans only need this README.
