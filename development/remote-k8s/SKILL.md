---
name: baas-local-remote-k8s
description: >-
  Run any Backbase BaaS Spring Boot service locally against a remote DEV Kubernetes
  runtime (port-forwards + optional local/remote database). Scaffolds the same
  deliverable as exchange-integration (profile, scripts, application-local, Postman,
  README). Works with Cursor and Claude Code. Use when the user asks to run a service
  locally connected to DEV/runtime, set up remote-k8s local development, or replace
  Docker Compose local-backend-setup for a single service in any baas-devops-* org.
---

# BaaS local + remote Kubernetes DEV

**Canonical repo:** `Backbase/local-backend-setup` → `development/remote-k8s`  
(alternative to Docker Compose in the same project).

**Agents:** Cursor · Claude Code (loads `SKILL.md` from
`~/.cursor/skills/baas-local-remote-k8s` or `~/.claude/skills/baas-local-remote-k8s`
after `./install.sh`).

**Humans:** only [`README.md`](./README.md) (supported types, install, prompt).

## Goal

In **any** BaaS GitHub / code repo (any org the engineer has access to), produce the
same local-dev setup as Bootcamp `exchange-integration`:

```text
local-remote-k8s/
  profile.yaml
  start-port-forwards.sh
  stop-port-forwards.sh
  run-local.sh
  .gitignore
  docker-compose-db.yml          # only if db=local
src/main/resources/application-local.yaml
postman/<service>-remote-k8s.postman_collection.json
postman/<runtime>-dev-local.postman_environment.json
README.md                        # “Run locally against DEV” section
.gitignore                       # ignores .local/ .state/
```

Optional database: **none** | **local** (Compose) | **remote** (PF / JDBC).

## Install (once per laptop)

From the share zip (or this folder):

```bash
./install.sh
# installs to BOTH:
#   ~/.cursor/skills/baas-local-remote-k8s
#   ~/.claude/skills/baas-local-remote-k8s
# and symlinks ~/bin/baas-local-dev
```

Canonical prompt (also in README):

```text
Use the baas-local-remote-k8s skill to set up my service and run it locally
against the DEV environment from my Kubernetes cluster.
```

## When the user says (examples)

Treat any of these as the **full flow** (doctor → setup → start → run):

- “Use the baas-local-remote-k8s skill to set up my service and run it locally against the DEV environment from my Kubernetes cluster.”
- “Use baas-local-remote-k8s — local + remote DEV k8s for this service.”
- “Run this service locally with connection to the DEV runtime”
- “Set this repo up like exchange-integration for remote k8s local dev”
- “Add local MSSQL like MAR” / “use remote DB” / “no database”

## Hard rules

1. **Never** overwrite `~/.kube/**` originals. Use a temp azurecli-converted copy.
2. **Never** commit credentials, keystores, passwords, or kubeconfigs.
3. Prefer **read-only** cluster discovery (`get svc/pods/secrets` for keystores only when needed).
4. Do **not** invent successful test results — execute checks.
5. Keep project-specific config under the service’s `local-remote-k8s/`.
6. Use the correct Maven profile from `~/.m2/settings.xml` (e.g. `-Pbaas-mar`, `-Pbaas-bootcamp`, `-Pbaas-<org>`).
7. Database is **optional**. Detect from `application*.yml` / `pom.xml`; ask if unclear.
8. After setup, tell the user which files to **commit** so teammates inherit the setup.

## Tooling

```bash
baas-local-dev                          # after install.sh (~/bin)
# or
~/.claude/skills/baas-local-remote-k8s/scripts/baas-local-dev
~/.cursor/skills/baas-local-remote-k8s/scripts/baas-local-dev
```

## Agent workflow (mandatory — full flow, do not stop at scaffold)

When the user pastes the standard prompt (or asks to run locally against DEV),
execute **all** phases in one go unless they ask for scaffold-only.

### Phase 0 — Auto prerequisites (do NOT quiz a long checklist)

Run first:

```bash
baas-local-dev doctor
# or: baas-local-dev doctor --runtime <name>
```

This **automatically** checks: `java` `mvn` `kubectl` `az` `kubelogin` `yq` `curl`,
repo `pom.xml`, `~/.kube/<runtime>/dev`, Maven profile in `~/.m2/settings.xml`,
and optionally cluster reachability.

- If **OK** → continue (do not ask “do you have kubeconfig?”).
- If **MISSING** → show only what failed and ask the user to fix those items (or confirm the runtime name).
- If cluster **WARN** → run `az login` device-code flow, then retry.

### How the agent knows which cluster (multi-org laptop)

Auto-detect — **do not ask** if this succeeds:

1. Open the **current service repo** (where the user pasted the prompt).
2. Read `git remote get-url origin` → e.g. `github.com/baas-devops-bootcamp/...` → runtime **`bootcamp`**.
3. Or path `.../baas-devops-mar/...` → **`mar`**.
4. Look up kubeconfig: `~/.kube/<runtime>/dev` (also `aws/dev` / `aks/dev`).
5. Maven: `-Pbaas-<runtime>` unless overridden.
6. Show mapping with `baas-local-dev detect` / `doctor` (also lists other `~/.kube/*/dev` on the laptop).

Only ask if: remote/path cannot be mapped, **or** expected kubeconfig file is missing (then list available `~/.kube/*/dev` and ask which one).

Examples: repo in `baas-devops-mar` → `~/.kube/mar/dev`; `baas-devops-eab` → `~/.kube/eab/dev`. Same laptop can have many orgs; **the open repo picks the cluster**.

Then classify:

1. Spring Boot / SSDK service?
2. Database: Liquibase/JPA → likely `local` or `remote`; pure integration → `none`.
3. Dependencies: `token-converter`, `access-control`, `edge` + Feign/serviceIds; note deployed name may differ (e.g. `currency-converter`).

### Phase 1 — Scaffold

```bash
baas-local-dev setup \
  --runtime <mar|bootcamp|...> \
  --maven-profile <baas-mar|...> \
  --db <none|local|remote> \
  --db-engine <mssql|mysql|postgres|oracle> \
  --services access-control,token-converter,edge,...
```

Do not clobber a good existing `application-local.yaml` — merge or ask.

### Phase 2 — Connect + run (required for the default prompt)

```bash
az login --scope 6dae42f8-4368-4678-94ff-3960e28e3630/.default --use-device-code   # if needed
export http_proxy=http://webproxy.infra.backbase.cloud:8888
export https_proxy=http://webproxy.infra.backbase.cloud:8888
export no_proxy=localhost,127.0.0.1

baas-local-dev start          # or ./local-remote-k8s/start-port-forwards.sh
baas-local-dev db start       # if database.mode is local|remote
# If bank API is only reachable from the cluster (or proving that pattern):
#   baas-local-dev bank-proxy inspect <working-integration-pod>
#   configure profile bank_proxy.mode=ephemeral (+ hostAliases / CA)
#   baas-local-dev bank-proxy apply && baas-local-dev bank-proxy forward
#   point application-local bank URL at http://127.0.0.1:<local_port>/...
# Do NOT use network-multitool as an HTTP proxy — connectivity check only.
baas-local-dev check
baas-local-dev run            # or ./local-remote-k8s/run-local.sh (long-running OK in background)
```

If `az login` needs device code, show the code and wait for the user.

### Phase 3 — Validate + handoff

Confirm app `/actuator/health` and forwarded deps. Point at Postman files.  
List commit-ready files (never `.local/` / `.state/` / secrets).

## Database modes

| Mode | When | What |
|---|---|---|
| `none` | No persistence | Skip compose / DB PF |
| `local` | MAR-style laptop DB | Compose + datasource in `application-local.yaml` |
| `remote` | Env DB | PF and/or JDBC from env; never commit secrets |

## Bank egress proxy

| `bank_proxy.mode` | What |
|---|---|
| `none` | App calls bank/FX URL directly from laptop (type 3) |
| `existing` | Port-forward env `bank-api-proxy` (type 2) |
| `ephemeral` | Deploy nginx reverse-proxy in DEV with upstream + `hostAliases` / CA, then PF (type 4) |

## On-prem (e.g. Bank Muscat)

`mode: route` — skip port-forwards; use OpenShift routes; proxy off for route health.

## Definition of done

- [ ] Full scaffold files present (profile, scripts, application-local, Postman, README)
- [ ] `start` (+ `db start` if needed) passes real checks
- [ ] Service runs with `local` profile
- [ ] No secrets committed
- [ ] Point humans at `README.md` for install + prompt

## Extra references

- `README.md` — supported types, install, prompt (single human doc)
- `examples/` — bootcamp (no DB) and mar (local MSSQL)
