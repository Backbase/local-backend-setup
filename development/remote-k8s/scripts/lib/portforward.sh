#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

start_forwards() {
  local file state pid_dir log_dir mode count idx name rport lport
  require_cmd kubectl
  require_cmd yq
  require_cmd curl

  file="$(profile_file)"
  mode="$(profile_field "$file" '.mode' 'port-forward')"
  if [[ "$mode" != "port-forward" ]]; then
    log "Profile mode=${mode} — skipping kubectl port-forwards."
    return 0
  fi

  ensure_cluster
  state="$(state_dir)"
  pid_dir="${state}/pids"
  log_dir="${state}/logs"
  mkdir -p "$pid_dir" "$log_dir" "${state}/local"
  rm -f "${state}/port-map.tsv" "${state}/port-map.tsv.tmp"

  # clean stale
  for f in "$pid_dir"/*.pid; do
    [[ -e "$f" ]] || continue
    pid="$(cat "$f" || true)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      die "Port-forwards already running for this profile (PID $pid). Run: baas-local-dev stop"
    fi
    rm -f "$f"
  done

  count="$(yq -r '.services | length // 0' "$file")"
  [[ "$count" -gt 0 ]] || die "No services[] in profile"

  local started=0 failed=0
  log "Starting port-forwards in namespace '${BAAS_NAMESPACE}'..."
  for ((idx=0; idx<count; idx++)); do
    name="$(yq -r ".services[$idx].name" "$file")"
    rport="$(yq -r ".services[$idx].remote_port // 8080" "$file")"
    lport="$(yq -r ".services[$idx].local_port" "$file")"
    [[ -n "$lport" && "$lport" != "null" ]] || die "services[$idx].local_port required"

    if ! kubectl get svc "$name" -n "$BAAS_NAMESPACE" --request-timeout=20s >/dev/null 2>&1; then
      warn "Service not found: ${name} — skipping"
      failed=$((failed + 1))
      continue
    fi

    local pid_file="${pid_dir}/${name}-${rport}.pid"
    local log_file="${log_dir}/${name}-${rport}.log"
    (
      nohup kubectl port-forward --address 127.0.0.1 -n "$BAAS_NAMESPACE" \
        "svc/${name}" "${lport}:${rport}" >"$log_file" 2>&1 </dev/null &
      echo $! > "$pid_file"
    ) &
    wait $! 2>/dev/null || true
    sleep 0.25
    pid="$(cat "$pid_file" 2>/dev/null || true)"
    printf '%s\t%s\t%s\n' "$name" "$lport" "$rport" >> "${state}/port-map.tsv.tmp"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      printf '  %-40s http://127.0.0.1:%s -> %s:%s (PID %s)\n' "$name" "$lport" "$name" "$rport" "$pid"
      started=$((started + 1))
    else
      warn "FAILED: ${name}"
      rm -f "$pid_file"
      failed=$((failed + 1))
    fi
  done
  [[ -f "${state}/port-map.tsv.tmp" ]] && mv "${state}/port-map.tsv.tmp" "${state}/port-map.tsv"

  # JWT pub keystore
  if [[ "$(profile_field "$file" '.jwt.download_pub_keystore' 'true')" == "true" ]]; then
    log "Downloading jwt-rsa-pub (+ password) for local JWT verification..."
    local local_dir root
    root="$(find_repo_root)"
    local_dir="${root}/local-remote-k8s/.local"
    mkdir -p "$local_dir"
    if kubectl get secret jwt-rsa-pub -n "$BAAS_NAMESPACE" --request-timeout=20s >/dev/null 2>&1; then
      kubectl get secret jwt-rsa-pub -n "$BAAS_NAMESPACE" \
        -o jsonpath='{.data.keystore_pub\.p12}' --request-timeout=30s \
        | base64 --decode > "${local_dir}/keystore_pub.p12"
      kubectl get secret jwt-rsa-password -n "$BAAS_NAMESPACE" \
        -o jsonpath='{.data.password}' --request-timeout=20s \
        | base64 --decode > "${local_dir}/keystore_password.txt"
      chmod 600 "${local_dir}/keystore_pub.p12" "${local_dir}/keystore_password.txt" 2>/dev/null || true
      log "Keystore: ${local_dir}/keystore_pub.p12"
    else
      warn "Secret jwt-rsa-pub not found — skip keystore download"
    fi
  fi

  # keeper
  nohup bash -c "while true; do sleep 30; a=0; for f in '${pid_dir}'/*.pid; do [[ -e \"\$f\" ]] || continue; p=\$(cat \"\$f\"); kill -0 \"\$p\" 2>/dev/null && a=\$((a+1)); done; [[ \$a -eq 0 ]] && exit 0; done" \
    >"${log_dir}/keeper.log" 2>&1 </dev/null &
  echo $! > "${pid_dir}/keeper.pid"
  disown "$(cat "${pid_dir}/keeper.pid")" 2>/dev/null || true

  log "Started=${started} Failed=${failed}  State=${state}"
  [[ "$failed" -eq 0 ]]
}

stop_forwards() {
  local state pid_dir stopped=0
  state="$(state_dir)"
  pid_dir="${state}/pids"
  [[ -d "$pid_dir" ]] || { log "Nothing to stop."; return 0; }
  if [[ -f "${state}/keeper.pid" ]]; then
    kill "$(cat "${state}/keeper.pid")" 2>/dev/null || true
    rm -f "${state}/keeper.pid"
  fi
  for f in "$pid_dir"/*.pid; do
    [[ -e "$f" ]] || continue
    pid="$(cat "$f" || true)"
    name="$(basename "$f" .pid)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      sleep 0.15
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
      log "Stopped ${name} (PID ${pid})"
      stopped=$((stopped + 1))
    fi
    rm -f "$f"
  done
  rm -f "${state}/port-map.tsv"
  log "Stopped ${stopped} process(es)."
}

status_forwards() {
  local state pid_dir
  state="$(state_dir)"
  pid_dir="${state}/pids"
  [[ -d "$pid_dir" ]] || { log "No state."; return 0; }
  [[ -f "${state}/port-map.tsv" ]] && column -t "${state}/port-map.tsv" 2>/dev/null || cat "${state}/port-map.tsv" 2>/dev/null || true
  for f in "$pid_dir"/*.pid; do
    [[ -e "$f" ]] || continue
    pid="$(cat "$f")"
    name="$(basename "$f" .pid)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      printf '  OK   %-40s PID %s\n' "$name" "$pid"
    else
      printf '  DEAD %-40s\n' "$name"
    fi
  done
}

run_checks() {
  local file count idx name url expect insecure code
  require_cmd curl
  file="$(profile_file)"
  count="$(yq -r '.checks | length // 0' "$file")"
  if [[ "$count" == "0" ]]; then
    # default: check each service local_port /actuator/health
    count="$(yq -r '.services | length // 0' "$file")"
    log "Running default health checks on ${count} forwarded service(s)..."
    for ((idx=0; idx<count; idx++)); do
      name="$(yq -r ".services[$idx].name" "$file")"
      lport="$(yq -r ".services[$idx].local_port" "$file")"
      code="$(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
        curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 15 \
        "http://127.0.0.1:${lport}/actuator/health" 2>/dev/null || echo 000)"
      if [[ "$code" =~ ^(200|401|403|503)$ ]]; then
        printf '  PASS  %-32s HTTP %s\n' "$name" "$code"
      else
        printf '  FAIL  %-32s HTTP %s\n' "$name" "$code"
      fi
    done
    return 0
  fi
  log "Running ${count} profile check(s)..."
  local failed=0
  for ((idx=0; idx<count; idx++)); do
    name="$(yq -r ".checks[$idx].name" "$file")"
    url="$(yq -r ".checks[$idx].url" "$file")"
    expect="$(yq -r ".checks[$idx].expect_http // \"200,401,403,503\"" "$file")"
    insecure="$(yq -r ".checks[$idx].insecure // false" "$file")"
    args=(-sS -o /dev/null -w '%{http_code}' --connect-timeout 8 --max-time 20)
    [[ "$insecure" == "true" ]] && args+=(-k)
    if [[ "$url" == http://127.0.0.1* || "$url" == http://localhost* || "$insecure" == "true" ]]; then
      code="$(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY curl "${args[@]}" "$url" 2>/dev/null || echo 000)"
    else
      code="$(curl "${args[@]}" "$url" 2>/dev/null || echo 000)"
    fi
    if [[ ",${expect}," == *",${code},"* ]]; then
      printf '  PASS  %-32s %s -> %s\n' "$name" "$url" "$code"
    else
      printf '  FAIL  %-32s %s -> %s (want %s)\n' "$name" "$url" "$code" "$expect"
      failed=$((failed + 1))
    fi
  done
  [[ "$failed" -eq 0 ]]
}
