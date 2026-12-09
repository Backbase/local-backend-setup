#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

db_mode() {
  profile_field "$(profile_file)" '.database.mode' 'none'
}

db_start() {
  local file mode engine root compose
  file="$(profile_file)"
  mode="$(db_mode)"
  root="$(find_repo_root)"

  case "$mode" in
    none)
      log "database.mode=none — nothing to start."
      ;;
    local)
      require_cmd docker
      engine="$(profile_field "$file" '.database.engine' 'mssql')"
      compose="${root}/local-remote-k8s/docker-compose-db.yml"
      [[ -f "$compose" ]] || die "Missing ${compose} — re-run init with --db local --db-engine ${engine}"
      log "Starting local ${engine} via docker compose..."
      docker compose -f "$compose" up -d
      log "Local DB starting. JDBC settings are in application-local.yaml / profile.database.jdbc"
      ;;
    remote)
      # Optional dedicated DB port-forward entry under database.remote
      local svc lport rport
      svc="$(profile_field "$file" '.database.remote.service')"
      if [[ -n "$svc" ]]; then
        ensure_cluster
        lport="$(profile_field "$file" '.database.remote.local_port' '1433')"
        rport="$(profile_field "$file" '.database.remote.remote_port' '1433')"
        local state pid_dir log_dir
        state="$(state_dir)"
        pid_dir="${state}/pids"
        log_dir="${state}/logs"
        mkdir -p "$pid_dir" "$log_dir"
        nohup kubectl port-forward --address 127.0.0.1 -n "$BAAS_NAMESPACE" \
          "svc/${svc}" "${lport}:${rport}" \
          >"${log_dir}/db-${svc}.log" 2>&1 </dev/null &
        echo $! > "${pid_dir}/db-${svc}.pid"
        disown $! 2>/dev/null || true
        log "DB port-forward: localhost:${lport} -> ${svc}:${rport}"
      else
        log "database.mode=remote — no database.remote.service set."
        log "Use JDBC URL from your env/secret (see profile.database.jdbc). Do not commit secrets."
        profile_field "$file" '.database.jdbc.url' | grep -q . && \
          log "profile.database.jdbc.url is set (redacted in logs)."
      fi
      ;;
    *)
      die "Unknown database.mode: ${mode}"
      ;;
  esac
}

db_stop() {
  local file mode root compose
  file="$(profile_file)"
  mode="$(db_mode)"
  root="$(find_repo_root)"
  case "$mode" in
    local)
      compose="${root}/local-remote-k8s/docker-compose-db.yml"
      if [[ -f "$compose" ]]; then
        docker compose -f "$compose" down || true
        log "Local DB compose stopped."
      fi
      ;;
    remote)
      local state pid_dir
      state="$(state_dir)"
      pid_dir="${state}/pids"
      for f in "$pid_dir"/db-*.pid; do
        [[ -e "$f" ]] || continue
        pid="$(cat "$f")"
        kill "$pid" 2>/dev/null || true
        rm -f "$f"
        log "Stopped $(basename "$f" .pid)"
      done
      ;;
    none) log "database.mode=none" ;;
  esac
}
