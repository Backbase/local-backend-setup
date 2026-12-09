# Local service + remote Kubernetes DEV

Second way to run a **custom** Backbase service on your laptop — without starting the full Docker Compose stack in this repository.

| Approach | Where | When |
|---|---|---|
| **Docker Compose** | [`../docker-compose`](../docker-compose) | Full local platform (many services, local registry, etc.) |
| **Remote Kubernetes** (this folder) | `development/remote-k8s` | Run **one** custom service locally; reuse DEV cluster deps via `kubectl port-forward` |

Reference implementation (Bootcamp):  
[baas-devops-bootcamp/exchange-integration](https://github.com/baas-devops-bootcamp/exchange-integration) — see its README section **“Run locally against Bootcamp DEV (remote Kubernetes)”**.

---

## Where this applies (service types)

| # | Service type | Status | Notes |
|---|---|---|---|
| 1 | **OOTB product services** | Out of scope | Not the intention of this tooling. Use Docker Compose or the deployed DEV env. |
| 2 | **Custom integration — no direct Core Bank API** (calls go via a **bank-api-proxy** / similar service already on the BaaS k8s env) | **Tested** | Port-forward the proxy (and usual deps: token-converter, access-control, edge, …) like any other ClusterIP service. |
| 3 | **Custom integration — direct Core Bank API**, reachable from the laptop (e.g. on Backbase VPN) | **Tested** | App calls the bank URL from the laptop; only BB platform deps need port-forward. Example pattern: Bootcamp `exchange-integration` calling a public FX API from local. |
| 4 | **Custom integration — direct Core Bank API**, reachable **only from the k8s env** (not from laptop) | **Not solved yet** | Laptop cannot open the bank endpoint. Needs a follow-up (e.g. tunnel/sidecar/proxy in-cluster, or keep that path running in DEV only). |
| 5 | **Custom service with a database** (e.g. retail onboarding / Liquibase) | **Tested** | `database.mode=local` (Compose MSSQL/MySQL/Postgres/Oracle + empty schema + Liquibase) **or** `database.mode=remote` (port-forward / JDBC to env DB — never commit secrets). |

This tooling targets **custom** services in `baas-devops-*` orgs (and similar), not replacing product OOTB local stacks.

---

## What you get

After install + setup in a service repo:

```text
local-remote-k8s/
  profile.yaml                 # runtime, kubeconfig, deps, DB mode
  start-port-forwards.sh
  stop-port-forwards.sh
  run-local.sh
  docker-compose-db.yml        # only if db=local
src/main/resources/application-local.yaml
postman/*-remote-k8s.postman_collection.json
postman/*-dev-local.postman_environment.json
README section for local + DEV
```

Same shape as Bootcamp `exchange-integration`.

---

## Install (once per laptop)

From this folder (or a clone of `local-backend-setup`):

```bash
cd local-backend-setup/development/remote-k8s
./install.sh
```

Installs the skill for **Cursor** and **Claude Code** (`~/.cursor/skills/…`, `~/.claude/skills/…`) and puts `baas-local-dev` on `~/bin`.

Requires: Java, Maven, `kubectl`, `az`, `kubelogin`, `yq`, `curl` (Docker only if `--db local`).

---

## Use (2 steps)

1. Open your **custom service** repo in Cursor or Claude.  
2. Paste the prompt from [`PROMPT.md`](./PROMPT.md):

```text
Use the baas-local-remote-k8s skill to set up my service and run it locally
against the DEV environment from my Kubernetes cluster.
```

The agent:

1. Runs `baas-local-dev doctor` (auto: tools, `~/.kube/<runtime>/dev`, Maven profile) — asks only if something is missing  
2. Detects BaaS org from **this** git remote / path (`baas-devops-bootcamp` → `bootcamp` → `~/.kube/bootcamp/dev`)  
3. Scaffolds files, starts port-forwards (+ DB if needed), runs with `spring.profiles.active=local`

### CLI without AI

```bash
cd /path/to/your-service
baas-local-dev doctor
baas-local-dev setup --db none \
  --services access-control,token-converter,edge
# or: --db local --db-engine mssql

./local-remote-k8s/start-port-forwards.sh
baas-local-dev db start          # if database.mode=local|remote
./local-remote-k8s/run-local.sh
```

`--runtime` is optional if the repo remote is `baas-devops-<name>/…`.

---

## How a typical flow works (like exchange-integration)

1. **Proxy + Azure** for AKS / Identity  
2. **Port-forward** DEV deps (and bank proxy when type 2)  
3. **Download** `jwt-rsa-pub` for verifying DEV internal JWTs locally  
4. **Run** the service with profile `local` + Spring Cloud simple discovery → `localhost:<forwarded-ports>`  
5. **Postman**: Identity → token-converter `/convert` → call local API with internal JWT  

Corporate proxy for Identity/AKS; `no_proxy=localhost,127.0.0.1` for port-forwards.

---

## Database modes

| Mode | Use |
|---|---|
| `none` | No persistence (many integrations) |
| `local` | Docker Compose DB on laptop + Liquibase |
| `remote` | Port-forward env DB and/or JDBC from env secrets (gitignored) |

---

## Multi-org laptops

Detection uses the **open service repo**, not “all orgs you can access”:

- `github.com/baas-devops-mar/...` → `~/.kube/mar/dev` + `-Pbaas-mar`  
- `github.com/baas-devops-bootcamp/...` → `~/.kube/bootcamp/dev` + `-Pbaas-bootcamp`  
- Preview: `baas-local-dev detect`

---

## Known gap (type 4)

If the Core Bank API is **only** routable from the cluster, a laptop process cannot call it directly. Possible future directions (not implemented here):

- Port-forward or expose an in-cluster **egress / bank proxy** and point local config at it  
- Run only that integration path in DEV and develop other layers locally  
- VPN/private link patterns specific to the bank network  

Until then, prefer type 2 (bank proxy on k8s) or type 3 (bank reachable on VPN).

---

## Package layout

| Path | Purpose |
|---|---|
| `SKILL.md` | Agent instructions (Cursor / Claude) |
| `PROMPT.md` | Short copy-paste prompt |
| `HOW-TO-USE.md` / `SHARE-WITH-COLLEAGUE.md` | Human handoff |
| `scripts/baas-local-dev` | CLI (`doctor`, `setup`, `start`, `run`, `db`, …) |
| `templates/` | Compose DB, Postman, wrapper scripts |
| `examples/` | Sample profiles (Bootcamp no-DB, MAR local MSSQL) |
| `install.sh` | Install skill + CLI on a laptop |
| `pack-share.sh` | Build a zip to share outside git |

---

## Related

- Docker Compose local platform: [`../docker-compose`](../docker-compose)  
- Example service README: Bootcamp [exchange-integration](https://github.com/baas-devops-bootcamp/exchange-integration)
