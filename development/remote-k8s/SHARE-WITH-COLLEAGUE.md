# Share with a colleague

Send: **`baas-local-remote-k8s-share.zip`**

She does **only two things**:

### 1. Install once (anywhere — not in the service repo)

```bash
unzip baas-local-remote-k8s-share.zip
cd baas-local-remote-k8s
./install.sh
```

### 2. Open her service in Cursor or Claude and paste

```text
Use the baas-local-remote-k8s skill to set up my service and run it locally
against the DEV environment from my Kubernetes cluster.
```

The agent auto-checks kube/tools, adds the files, port-forwards DEV, and runs the service.
Same text is in **PROMPT.md** inside the zip.
