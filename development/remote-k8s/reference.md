# Reference — BaaS local + remote DEV

## Maven profiles (`~/.m2/settings.xml`)

| Runtime / org | Typical `-P` | Kubeconfig |
|---|---|---|
| baas-devops-mar | `baas-mar` | `~/.kube/mar/dev` |
| baas-devops-bootcamp | `baas-bootcamp` | `~/.kube/bootcamp/dev` |
| baas-devops-eab | `baas-eab` | `~/.kube/eab/dev` (if present) |
| baas-devops-bncr | `baas-bncr` | `~/.kube/bncr/dev` |
| Bank Muscat on-prem | `muscat` | routes / OpenShift (mode: route) |

Always confirm against the user’s `settings.xml`.

## Azure auth

```bash
export http_proxy=http://webproxy.infra.backbase.cloud:8888
export https_proxy=http://webproxy.infra.backbase.cloud:8888
az login --scope 6dae42f8-4368-4678-94ff-3960e28e3630/.default --use-device-code
```

Scripts copy kubeconfig and run `kubelogin convert-kubeconfig -l azurecli` on the **copy only**.

## Database guidance

| Signal in repo | Suggested mode |
|---|---|
| No datasource / no Liquibase / pure integration | `none` |
| Liquibase + SQL Server (MAR flow services) | `local` + `mssql` |
| Liquibase + MySQL | `local` + `mysql` |
| Must use env data / schemas already populated | `remote` (+ PF or JDBC from secret, gitignored) |

Remote DB secrets must never be committed. Prefer env vars / `.local/` files gitignored.

## Troubleshooting

| Issue | Fix |
|---|---|
| device-code / forbidden | `az login` with AKS server app scope |
| Port already in use | `baas-local-dev stop`; don’t run two profiles sharing 18080 |
| PKIX Maven | Use correct `-Pbaas-*` profile; corporate truststore |
| JWT 401 on local API | Download pub keystore (`jwt.download_pub_keystore: true`) and use converted internal token |
| AC permission 401 S2S | Set `BB_CLIENT_SECRET` or keep a local-only permission stub for laptop DEV |
| Identity 403 without proxy | Keep corporate proxy for Identity; `no_proxy` for localhost |

## User prompt cheatsheet (for humans)

> In this BaaS service repo, use the **baas-local-remote-k8s** skill: run it locally against the DEV runtime. Detect whether we need a database (none / local MSSQL like MAR / remote). Init `local-remote-k8s/`, start port-forwards, run with `local` profile, and update the README.
