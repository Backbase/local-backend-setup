# Prompt — Cursor or Claude

Canonical home: [`Backbase/local-backend-setup`](https://github.com/Backbase/local-backend-setup) → `development/remote-k8s`.

After `./install.sh` once, open the **service repo** and paste:

---

```text
Use the baas-local-remote-k8s skill to set up my service and run it locally
against the DEV environment from my Kubernetes cluster.
```

---

That’s enough. The skill picks the **cluster from this git repo** automatically and follows the applicability rules in `README.md` (custom integrations / DB services — not OOTB product stacks; Core Bank–only-from-k8s is still an open gap).
