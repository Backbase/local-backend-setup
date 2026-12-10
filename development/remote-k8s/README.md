# Local service + remote Kubernetes DEV

Run **one custom** Backbase service on your laptop against a remote BaaS DEV cluster (`kubectl port-forward`), instead of starting the full [Docker Compose](../docker-compose) stack.

Reference service: [baas-devops-bootcamp/exchange-integration](https://github.com/baas-devops-bootcamp/exchange-integration) (README section *Run locally against Bootcamp DEV*).

---

## What is supported

| # | Service type | Status |
|---|---|---|
| 1 | OOTB product services | **Out of scope** — use Docker Compose or deployed DEV |
| 2 | Custom integration via **bank-api-proxy** (or similar) already on k8s — app does not call Core Bank directly | **Tested** — port-forward that Service like any other dep |
| 3 | Custom integration with **direct Core Bank API**, reachable from the laptop (e.g. Backbase VPN) | **Tested** — only BB platform deps need port-forward |
| 4 | Custom integration with **direct Core Bank API**, reachable **only from the cluster** (not from laptop) | **Pattern added** — ephemeral **nginx reverse-proxy** in the namespace (same `hostAliases` / CA as a working integration pod), then port-forward; point local bank URL at `http://127.0.0.1:<port>`. Prove on Bootcamp FX API even though it is also reachable directly. |
| 5 | Custom service with a **database** (e.g. retail onboarding) — local Liquibase DB or remote env DB | **Tested** — `--db local` or `--db remote` |
| 6 | Custom integration / custom service (e.g. retail) with **Azure Service Bus** (or other MQ) | **Not tested yet** — intent is to reuse the **same** DEV Service Bus from the laptop via connection string / config in `application-local` (no local MQ). Similar idea to remote DB; wire-up and validation still TBD. |

Targets custom services in `baas-devops-*` orgs (and similar), not OOTB product stacks.

---

## How it works

Same idea as [Telepresence](https://www.getambassador.io/docs/telepresence)-style local development: **one service on your laptop**, everything else stays in the remote **Kubernetes DEV** cluster. Instead of a traffic-intercept agent, we use **`kubectl port-forward`** (plus optional in-cluster **bank-proxy**) so your local Spring Boot process talks to DEV deps on `127.0.0.1`.

![Local Spring Boot + remote Kubernetes DEV via kubectl port-forward](docs/baas-local-remote-k8s-architecture.jpg)

| # | Path |
|---|---|
| 1–3 | Local app (and Postman) use **localhost** → `kubectl port-forward` tunnels into DEV Services (`Identity`, `token-converter`, `access-control`, Edge, …) |
| 4 | When the Core Bank / FX host is **only reachable from the cluster**, traffic goes local → port-forward → **bank-proxy (nginx)** → Core Bank / FX |

Your laptop runs **one** Spring Boot process with `spring.profiles.active=local`. Spring Cloud simple discovery in `application-local` points platform service names at those localhost ports.

### Request sequence (detail)

```mermaid
sequenceDiagram
  autonumber
  actor Client as Postman / curl
  participant App as Local Spring Boot<br/>(profile=local)
  participant PF as kubectl port-forward
  participant Deps as DEV Services<br/>Identity / TC / AC / Edge
  participant Proxy as bank-proxy<br/>(optional)
  participant Bank as Core Bank / FX

  Client->>App: client-api (+ JWT after Identity→/convert)
  App->>PF: call dep on 127.0.0.1:port
  PF->>Deps: tunnel to cluster Service
  Deps-->>PF: response
  PF-->>App: response
  opt Bank only reachable from cluster
    App->>PF: bank URL → 127.0.0.1:18443
    PF->>Proxy: nginx reverse-proxy
    Proxy->>Bank: cluster egress / hostAliases
    Bank-->>Proxy: response
    Proxy-->>App: response
  end
  App-->>Client: 200 / business response
```

Type **3** skips the proxy: the app calls the bank URL directly (VPN). Type **2** port-forwards an **existing** env `bank-api-proxy` instead of deploying ephemeral nginx.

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

## Bank API via in-cluster proxy (types 2 & 4)

Your laptop often **cannot** open the Core Bank URL. A pod in DEV **can** (private DNS / IP allow-list / mTLS). See path **4** in the architecture diagram above. Pattern:

```text
local Spring Boot  →  kubectl port-forward  →  proxy Pod/Service in DEV  →  Bank API
```

**Do not use `network-multitool` as the proxy.** That image is for interactive checks (`curl`, `dig`, `hostAliases` experiments). It does not reverse-proxy HTTP for your app.

| Approach | When |
|---|---|
| **existing** | Env already has `bank-api-proxy` (or similar) — add it to `services[]` or `bank_proxy.existing` and port-forward |
| **ephemeral** | No shared proxy — deploy a short-lived **nginx** reverse-proxy with the same `hostAliases` / CA as a working integration pod |

### Inspect a working integration pod (copy DNS / certs)

```bash
baas-local-dev bank-proxy inspect <integration-pod-name>
```

Copy `hostAliases` (and CA secret name if present) into `local-remote-k8s/profile.yaml`.

### Ephemeral proxy + port-forward

In `profile.yaml`:

```yaml
bank_proxy:
  mode: ephemeral
  ephemeral:
    name: baas-local-bank-proxy
    upstream_url: https://evtest-currencies-impl.api.ghanabank.co.uk
    local_port: 18443
    host_aliases:
      - ip: 172.123.224.13
        hostname: evtest-currencies-impl.api.ghanabank.co.uk
```

```bash
baas-local-dev bank-proxy apply
baas-local-dev bank-proxy forward
# Point application-local bank/FX URL at http://127.0.0.1:18443/...
baas-local-dev bank-proxy stop      # stop PF only
baas-local-dev bank-proxy delete    # remove Deployment/Service/ConfigMap
```

**Bootcamp demo (exchange-integration):** profile already has `bank_proxy.mode=ephemeral` for FX. `baas-local-dev start` applies the proxy and port-forwards `:18443`; `application-local.yaml` points `exchange.api.url` at `http://127.0.0.1:18443/v6/...`.

Default image is Backbase shared ACR **`network-multitool`** (includes nginx; Docker Hub is often Kyverno-blocked). Override with `BAAS_BANK_PROXY_IMAGE=...` if needed.

---

## Notes

- **Type 6 (MQ / Azure Service Bus):** not validated yet. Expected approach: point local profile at the **same** DEV Service Bus (connection string / namespace from env secrets — never commit). DB (type 5) is tested; MQ still needs a proof run.  
- Share with a colleague: they clone this repo (or this folder), run `./install.sh`, then use the prompt above in their service.  
- Agent details live in `SKILL.md` (required for Cursor/Claude after install). Humans only need this README.
