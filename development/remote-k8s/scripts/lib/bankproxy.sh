#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# Prefer Backbase shared ACR — many clusters Kyverno-block Docker Hub
DEFAULT_PROXY_IMAGE="${BAAS_BANK_PROXY_IMAGE:-crbackbasesharedprd874.azurecr.io/network-multitool:0.2.0}"
DEFAULT_PROXY_NAME="baas-local-bank-proxy"
DEFAULT_LOCAL_PORT="18443"

bank_proxy_mode() {
  profile_field "$(profile_file)" '.bank_proxy.mode' 'none'
}

# Parse upstream URL → scheme host port (empty port if default)
# sets: UP_SCHEME UP_HOST UP_PORT_SUFFIX (":443" or "" for nginx proxy_pass)
parse_upstream_url() {
  local url="$1"
  [[ -n "$url" ]] || die "upstream URL required"
  if [[ "$url" =~ ^(https?)://([^/:]+)(:([0-9]+))?(/.*)?$ ]]; then
    UP_SCHEME="${BASH_REMATCH[1]}"
    UP_HOST="${BASH_REMATCH[2]}"
    local port="${BASH_REMATCH[4]}"
    if [[ -n "$port" ]]; then
      UP_PORT_SUFFIX=":${port}"
    else
      UP_PORT_SUFFIX=""
    fi
  else
    die "Invalid upstream URL (expected https://host[:port][/path]): $url"
  fi
}

render_nginx_conf() {
  local scheme="$1" host="$2" port_suffix="$3" verify="${4:-off}" ca_line="${5:-}"
  local tmpl="${TEMPLATES_DIR}/bank-proxy/nginx.conf.tmpl"
  [[ -f "$tmpl" ]] || die "Missing template: $tmpl"
  sed \
    -e "s|__UPSTREAM_SCHEME__|${scheme}|g" \
    -e "s|__UPSTREAM_HOST__|${host}|g" \
    -e "s|__UPSTREAM_PORT__|${port_suffix}|g" \
    -e "s|__PROXY_SSL_VERIFY__|${verify}|g" \
    -e "s|__PROXY_SSL_TRUSTED_CERT_LINE__|${ca_line}|g" \
    "$tmpl"
}

render_host_aliases_block() {
  # Reads host_aliases from profile or empty; prints YAML under spec: (indented)
  local file="$1"
  local count
  count="$(yq -r '.bank_proxy.ephemeral.host_aliases | length // 0' "$file" 2>/dev/null || echo 0)"
  if [[ "$count" == "0" || "$count" == "null" ]]; then
    printf '      # no hostAliases — DNS must resolve inside the cluster\n'
    return 0
  fi
  echo "      hostAliases:"
  local i ip hn
  for ((i=0; i<count; i++)); do
    ip="$(yq -r ".bank_proxy.ephemeral.host_aliases[$i].ip" "$file")"
    hn="$(yq -r ".bank_proxy.ephemeral.host_aliases[$i].hostname // .bank_proxy.ephemeral.host_aliases[$i].hostnames[0]" "$file")"
    echo "        - ip: \"${ip}\""
    echo "          hostnames:"
    echo "            - \"${hn}\""
  done
}

bank_proxy_apply() {
  local file root name ns image upstream verify ca_secret outdir manifest
  local up_scheme up_host up_port_suffix nginx_conf nginx_indented aliases ca_mount ca_vol ca_line
  require_cmd kubectl
  require_cmd yq

  file="$(profile_file)"
  root="$(find_repo_root)"
  ensure_cluster

  if [[ "$(bank_proxy_mode)" == "existing" ]]; then
    log "bank_proxy.mode=existing — use services[] port-forward for the env bank-api-proxy (no ephemeral apply)."
    return 0
  fi
  if [[ "$(bank_proxy_mode)" != "ephemeral" && "$(bank_proxy_mode)" != "none" ]]; then
    :
  fi

  # Allow CLI overrides even if profile mode is none (Bootcamp demo)
  upstream="${BANK_PROXY_UPSTREAM:-$(profile_field "$file" '.bank_proxy.ephemeral.upstream_url')}"
  [[ -n "$upstream" ]] || die "Set bank_proxy.ephemeral.upstream_url in profile.yaml or BANK_PROXY_UPSTREAM=https://host"

  name="$(profile_field "$file" '.bank_proxy.ephemeral.name' "$DEFAULT_PROXY_NAME")"
  name="${BANK_PROXY_NAME:-$name}"
  ns="${BAAS_NAMESPACE}"
  image="$(profile_field "$file" '.bank_proxy.ephemeral.image' "$DEFAULT_PROXY_IMAGE")"
  image="${BAAS_BANK_PROXY_IMAGE:-$image}"
  verify="$(profile_field "$file" '.bank_proxy.ephemeral.tls.verify' 'off')"
  ca_secret="$(profile_field "$file" '.bank_proxy.ephemeral.tls.ca_secret' '')"

  parse_upstream_url "$upstream"
  up_scheme="$UP_SCHEME"
  up_host="$UP_HOST"
  up_port_suffix="$UP_PORT_SUFFIX"

  ca_line=""
  ca_mount=""
  ca_vol=""
  if [[ -n "$ca_secret" ]]; then
    ca_line="proxy_ssl_trusted_certificate /etc/nginx/certs/ca.crt;"
    verify="${verify:-on}"
    ca_mount="$(cat <<EOF
            - name: bank-ca
              mountPath: /etc/nginx/certs
              readOnly: true
EOF
)"
    ca_vol="$(cat <<EOF
        - name: bank-ca
          secret:
            secretName: ${ca_secret}
            items:
              - key: ca.crt
                path: ca.crt
EOF
)"
  fi

  nginx_conf="$(render_nginx_conf "$up_scheme" "$up_host" "$up_port_suffix" "$verify" "$ca_line")"
  nginx_indented="$(printf '%s\n' "$nginx_conf" | sed 's/^/    /')"
  aliases="$(render_host_aliases_block "$file")"

  outdir="${root}/local-remote-k8s/.local/bank-proxy"
  mkdir -p "$outdir"
  manifest="${outdir}/manifest.yaml"
  printf '%s\n' "$nginx_indented" > "${outdir}/nginx.indented.conf"
  printf '%s\n' "$aliases" > "${outdir}/hostAliases.yaml"
  printf '%s\n' "$ca_mount" > "${outdir}/ca.mount.yaml"
  printf '%s\n' "$ca_vol" > "${outdir}/ca.volume.yaml"

  local tmpl="${TEMPLATES_DIR}/bank-proxy/manifest.yaml.tmpl"
  {
    while IFS= read -r line || [[ -n "$line" ]]; do
      case "$line" in
        *__NGINX_CONF_INDENTED__*) cat "${outdir}/nginx.indented.conf" ;;
        *__HOST_ALIASES_BLOCK__*) cat "${outdir}/hostAliases.yaml" ;;
        *__CA_VOLUME_MOUNT__*) [[ -s "${outdir}/ca.mount.yaml" ]] && cat "${outdir}/ca.mount.yaml" ;;
        *__CA_VOLUME__*) [[ -s "${outdir}/ca.volume.yaml" ]] && cat "${outdir}/ca.volume.yaml" ;;
        *)
          line="${line//__PROXY_NAME__/${name}}"
          line="${line//__NAMESPACE__/${ns}}"
          line="${line//__PROXY_IMAGE__/${image}}"
          printf '%s\n' "$line"
          ;;
      esac
    done < "$tmpl"
  } > "$manifest"

  log "Applying ephemeral bank egress proxy '${name}' in namespace '${ns}'..."
  log "  upstream: ${up_scheme}://${up_host}${up_port_suffix}"
  log "  manifest: ${manifest}"
  kubectl apply -f "$manifest" --request-timeout=60s
  kubectl -n "$ns" rollout status "deployment/${name}" --timeout=120s
  log "Proxy ready. Next: baas-local-dev bank-proxy forward"
  log "Point your local bank URL at http://127.0.0.1:<local_port>/... (see profile bank_proxy.ephemeral.local_port)"
}

bank_proxy_delete() {
  local file name ns
  file="$(profile_file)"
  ensure_cluster
  name="$(profile_field "$file" '.bank_proxy.ephemeral.name' "$DEFAULT_PROXY_NAME")"
  name="${BANK_PROXY_NAME:-$name}"
  ns="${BAAS_NAMESPACE}"
  log "Deleting ephemeral bank proxy '${name}' (Deployment/Service/ConfigMap)..."
  kubectl -n "$ns" delete deployment,service,configmap \
    -l "app.kubernetes.io/name=${name},app.kubernetes.io/managed-by=baas-local-dev" \
    --ignore-not-found --request-timeout=60s
  log "Deleted (if present)."
}

bank_proxy_forward() {
  local file name lport state pid_dir log_dir
  file="$(profile_file)"
  ensure_cluster
  name="$(profile_field "$file" '.bank_proxy.ephemeral.name' "$DEFAULT_PROXY_NAME")"
  if [[ "$(bank_proxy_mode)" == "existing" ]]; then
    name="$(profile_field "$file" '.bank_proxy.existing.service' 'bank-api-proxy')"
  fi
  name="${BANK_PROXY_NAME:-$name}"
  lport="$(profile_field "$file" '.bank_proxy.ephemeral.local_port' "$DEFAULT_LOCAL_PORT")"
  if [[ "$(bank_proxy_mode)" == "existing" ]]; then
    lport="$(profile_field "$file" '.bank_proxy.existing.local_port' "$lport")"
  fi
  lport="${BANK_PROXY_LOCAL_PORT:-$lport}"

  state="$(state_dir)"
  pid_dir="${state}/pids"
  log_dir="${state}/logs"
  mkdir -p "$pid_dir" "$log_dir"

  if ! kubectl get svc "$name" -n "$BAAS_NAMESPACE" --request-timeout=20s >/dev/null 2>&1; then
    die "Service ${name} not found in ${BAAS_NAMESPACE}. Run: baas-local-dev bank-proxy apply"
  fi

  local pid_file="${pid_dir}/bank-proxy-${name}.pid"
  if [[ -f "$pid_file" ]] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
    log "Already forwarding ${name} (PID $(cat "$pid_file")) → http://127.0.0.1:${lport}"
    return 0
  fi

  # Keep KUBECONFIG/proxy in the child env (needed after ensure_cluster)
  nohup env \
    KUBECONFIG="${KUBECONFIG}" \
    http_proxy="${http_proxy:-}" https_proxy="${https_proxy:-}" \
    no_proxy="${no_proxy:-localhost,127.0.0.1}" \
    kubectl port-forward --address 127.0.0.1 -n "$BAAS_NAMESPACE" \
    "svc/${name}" "${lport}:8080" \
    >"${log_dir}/bank-proxy-${name}.log" 2>&1 </dev/null &
  echo $! > "$pid_file"
  disown "$(cat "$pid_file")" 2>/dev/null || true

  local i code="000"
  for i in $(seq 1 20); do
    if ! kill -0 "$(cat "$pid_file")" 2>/dev/null; then
      die "Port-forward process exited — see ${log_dir}/bank-proxy-${name}.log"
    fi
    code="$(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
      curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 --max-time 2 \
      "http://127.0.0.1:${lport}/healthz" 2>/dev/null || echo 000)"
    [[ "$code" == "200" ]] && break
    sleep 0.5
  done
  if [[ "$code" == "200" ]]; then
    log "Port-forward: http://127.0.0.1:${lport} → svc/${name}:8080 (PID $(cat "$pid_file")) healthz=200"
  else
    warn "Port-forward started (PID $(cat "$pid_file")) but healthz not ready yet (HTTP ${code}). See ${log_dir}/bank-proxy-${name}.log"
  fi
}

# Called from start when profile has bank_proxy.mode=ephemeral|existing
bank_proxy_on_start() {
  local mode
  mode="$(bank_proxy_mode)"
  case "$mode" in
    ephemeral)
      # Apply if Service missing; always ensure forward
      if ! kubectl get svc "$(profile_field "$(profile_file)" '.bank_proxy.ephemeral.name' "$DEFAULT_PROXY_NAME")" \
        -n "${BAAS_NAMESPACE}" --request-timeout=15s >/dev/null 2>&1; then
        bank_proxy_apply
      else
        log "Ephemeral bank proxy Service already present."
      fi
      bank_proxy_forward
      ;;
    existing)
      bank_proxy_forward
      ;;
    none|"") ;;
    *) warn "Unknown bank_proxy.mode=${mode} — skip" ;;
  esac
}

bank_proxy_stop_forward() {
  local state pid_dir
  state="$(state_dir)"
  pid_dir="${state}/pids"
  for f in "$pid_dir"/bank-proxy-*.pid; do
    [[ -e "$f" ]] || continue
    pid="$(cat "$f")"
    kill "$pid" 2>/dev/null || true
    rm -f "$f"
    log "Stopped $(basename "$f" .pid)"
  done
}

# Inspect a running integration pod for hostAliases / useful hints to copy into profile
bank_proxy_inspect() {
  local pod="${1:-}"
  [[ -n "$pod" ]] || die "Usage: baas-local-dev bank-proxy inspect <pod-name>"
  ensure_cluster
  log "Inspecting pod/${pod} in ${BAAS_NAMESPACE} (hostAliases, DNS-related env, volume mounts)..."
  echo
  echo "=== hostAliases ==="
  kubectl get pod "$pod" -n "$BAAS_NAMESPACE" -o jsonpath='{.spec.hostAliases}' 2>/dev/null | jq . 2>/dev/null \
    || kubectl get pod "$pod" -n "$BAAS_NAMESPACE" -o yaml | sed -n '/hostAliases:/,/containers:/p' | head -40
  echo
  echo "=== volumeMounts (first container) ==="
  kubectl get pod "$pod" -n "$BAAS_NAMESPACE" -o json \
    | jq -r '.spec.containers[0].volumeMounts // [] | .[] | "\(.name)\t\(.mountPath)"' 2>/dev/null || true
  echo
  echo "=== volumes ==="
  kubectl get pod "$pod" -n "$BAAS_NAMESPACE" -o json \
    | jq -r '.spec.volumes // [] | .[] | .name + " → " + ((.secret.secretName // .configMap.name // .persistentVolumeClaim.claimName // .emptyDir // "other")|tostring)' 2>/dev/null || true
  echo
  log "Copy hostAliases into profile.yaml under bank_proxy.ephemeral.host_aliases,"
  log "and if a CA secret is mounted, set bank_proxy.ephemeral.tls.ca_secret."
}

cmd_bank_proxy() {
  local sub="${1:-}"
  shift || true
  case "$sub" in
    apply) bank_proxy_apply "$@" ;;
    delete|rm) bank_proxy_delete "$@" ;;
    forward|start) bank_proxy_forward "$@" ;;
    stop) bank_proxy_stop_forward "$@" ;;
    inspect) bank_proxy_inspect "$@" ;;
    *)
      cat <<'EOF'
Usage:
  baas-local-dev bank-proxy apply     Deploy ephemeral nginx reverse-proxy in the cluster
  baas-local-dev bank-proxy forward   Port-forward proxy Service to localhost
  baas-local-dev bank-proxy stop      Stop proxy port-forward only
  baas-local-dev bank-proxy delete    Remove ephemeral proxy from the cluster
  baas-local-dev bank-proxy inspect <pod>   Dump hostAliases / mounts from a reference pod

Profile: bank_proxy.mode = none | existing | ephemeral
  existing   → port-forward an already-deployed bank-api-proxy (add to services[] or bank_proxy.existing)
  ephemeral  → create nginx proxy with upstream URL + optional hostAliases / CA (type 2/4)

network-multitool pods are for connectivity checks only — they are not an HTTP reverse proxy.
EOF
      [[ -n "$sub" ]] && die "Unknown bank-proxy command: $sub"
      ;;
  esac
}
