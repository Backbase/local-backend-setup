#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# List runtimes that have a DEV kubeconfig on this laptop:
#   ~/.kube/<runtime>/dev
#   ~/.kube/<runtime>/aws/dev  (also accepted)
list_available_kube_runtimes() {
  local d name
  [[ -d "${HOME}/.kube" ]] || return 0
  for d in "${HOME}/.kube"/*; do
    [[ -d "$d" ]] || continue
    name="$(basename "$d")"
    [[ "$name" == http-cache || "$name" == cache ]] && continue
    if [[ -f "${d}/dev" || -f "${d}/aws/dev" || -f "${d}/aks/dev" ]]; then
      printf '%s\n' "$name"
    fi
  done | sort -u
}

resolve_kubeconfig_for_runtime() {
  local runtime="$1"
  if [[ -f "${HOME}/.kube/${runtime}/dev" ]]; then
    printf '%s' "${HOME}/.kube/${runtime}/dev"
  elif [[ -f "${HOME}/.kube/${runtime}/aws/dev" ]]; then
    printf '%s' "${HOME}/.kube/${runtime}/aws/dev"
  elif [[ -f "${HOME}/.kube/${runtime}/aks/dev" ]]; then
    printf '%s' "${HOME}/.kube/${runtime}/aks/dev"
  else
    printf ''
  fi
}

# Map current BaaS git repo → runtime short name (mar, bootcamp, eab, …)
# Priority: existing profile → git remote org → parent folder path → pom hint
detect_runtime_from_repo() {
  local root remote org path_hit
  root="$(find_repo_root_soft 2>/dev/null || pwd)"

  if [[ -f "$root/local-remote-k8s/profile.yaml" ]]; then
    local kc name
    kc="$(profile_field "$root/local-remote-k8s/profile.yaml" '.environment.kubeconfig')"
    if [[ "$kc" =~ /\.kube/([^/]+)/ ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return 0
    fi
    name="$(profile_field "$root/local-remote-k8s/profile.yaml" '.name')"
    if [[ "$name" == *-* ]]; then
      printf '%s' "${name%%-*}"
      return 0
    fi
  fi

  remote="$(git -C "$root" remote get-url origin 2>/dev/null || true)"
  # https://github.com/baas-devops-bootcamp/exchange-integration.git
  # git@github.com:baas-devops-mar/arb-retail-ekyc.git
  if [[ "$remote" =~ baas-devops-([A-Za-z0-9]+) ]]; then
    printf '%s' "$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
    return 0
  fi
  # Non baas-devops org that still matches a ~/.kube/<org>/dev folder
  if [[ "$remote" =~ github\.com[:/]([^/]+) ]]; then
    org="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
    org="${org#baas-devops-}"
    if [[ -n "$(resolve_kubeconfig_for_runtime "$org")" ]]; then
      printf '%s' "$org"
      return 0
    fi
  fi

  # Path: .../baas-devops-bootcamp/exchange-integration
  if [[ "$root" =~ baas-devops-([A-Za-z0-9]+) ]]; then
    printf '%s' "$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
    return 0
  fi

  printf ''
}

detect_evidence() {
  local root remote
  root="$(find_repo_root_soft 2>/dev/null || pwd)"
  remote="$(git -C "$root" remote get-url origin 2>/dev/null || echo '<no git remote>')"
  printf 'repo:   %s\n' "$root"
  printf 'remote: %s\n' "$remote"
}

check_cmd_ok() {
  local name="$1"
  if command -v "$name" >/dev/null 2>&1; then
    printf '  OK     %s (%s)\n' "$name" "$(command -v "$name")"
    return 0
  fi
  printf '  MISSING %s\n' "$name"
  return 1
}

cmd_detect() {
  local runtime kc
  echo "=== Auto-detect BaaS runtime from this repo ==="
  detect_evidence
  echo
  runtime="$(detect_runtime_from_repo)"
  if [[ -n "$runtime" ]]; then
    echo "Detected runtime:  ${runtime}"
    echo "Maven profile:     baas-${runtime}  (override with --maven-profile if different)"
    kc="$(resolve_kubeconfig_for_runtime "$runtime")"
    if [[ -n "$kc" ]]; then
      echo "Kubeconfig:        ${kc}"
    else
      echo "Kubeconfig:        MISSING — expected ~/.kube/${runtime}/dev"
    fi
  else
    echo "Detected runtime:  <unknown>"
    echo "Could not map git remote / path to a BaaS org."
  fi
  echo
  echo "DEV kubeconfigs found on this laptop (~/.kube/<name>/dev):"
  list_available_kube_runtimes | sed 's/^/  - /' || echo "  (none)"
  if [[ -n "$runtime" ]] && [[ -z "$(resolve_kubeconfig_for_runtime "$runtime")" ]]; then
    echo
    echo "Ask the user which of the above runtimes to use, or place kubeconfig at:"
    echo "  ~/.kube/${runtime}/dev"
  fi
}

cmd_doctor() {
  local runtime="" maven="" missing=0 warn_n=0 kc=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --runtime) runtime="$2"; shift 2 ;;
      --maven-profile) maven="$2"; shift 2 ;;
      *) die "Unknown doctor flag: $1 (use --runtime / --maven-profile)" ;;
    esac
  done

  log "Prerequisite check (automatic)"
  echo
  echo "Repo → cluster mapping:"
  detect_evidence | sed 's/^/  /'
  echo

  if [[ -z "$runtime" ]]; then
    runtime="$(detect_runtime_from_repo)"
  fi
  if [[ -z "$maven" && -n "$runtime" ]]; then
    maven="baas-${runtime}"
  fi
  kc="$(resolve_kubeconfig_for_runtime "${runtime:-}")"

  echo "Detected / requested:"
  echo "  runtime:       ${runtime:-<unknown — will ask you>}"
  echo "  maven profile: ${maven:-<unknown>}"
  echo "  kubeconfig:    ${kc:-~/.kube/${runtime:-<runtime>}/dev}"
  echo
  echo "Other DEV kubeconfigs on this laptop:"
  while IFS= read -r rt; do
    printf '  - ~/.kube/%s/dev\n' "$rt"
  done < <(list_available_kube_runtimes) || echo "  (none)"
  echo

  echo "CLI tools:"
  for c in java mvn kubectl az kubelogin yq curl; do
    check_cmd_ok "$c" || missing=$((missing + 1))
  done
  if command -v docker >/dev/null 2>&1; then
    printf '  OK     docker (needed only for --db local)\n'
  else
    printf '  SKIP   docker (only required if database.mode=local)\n'
    warn_n=$((warn_n + 1))
  fi

  echo
  echo "Repo:"
  local root
  if root="$(find_repo_root_soft 2>/dev/null)"; then
    printf '  OK     service root %s\n' "$root"
    if [[ -f "$root/pom.xml" ]]; then
      printf '  OK     pom.xml (Spring Boot)\n'
    elif [[ -f "$root/package.json" ]]; then
      printf '  OK     package.json (non-Java — detect/kube OK; run may not apply)\n'
    else
      printf '  WARN   no pom.xml — setup/run expects a Spring Boot service\n'
      warn_n=$((warn_n + 1))
    fi
  else
    printf '  MISSING service repo (.git / pom.xml) — cd into the service first\n'
    missing=$((missing + 1))
  fi

  echo
  echo "Kubeconfig for this BaaS repo:"
  if [[ -z "$runtime" ]]; then
    printf '  ASK    Could not detect which BaaS org/cluster from git remote or path.\n'
    printf '         Available on laptop:\n'
    list_available_kube_runtimes | sed 's/^/           ~/.kube\//' | sed 's|$|/dev|' || true
    printf '         Tell the agent which runtime to use (e.g. mar, bootcamp, eab).\n'
    missing=$((missing + 1))
  elif [[ -n "$kc" ]]; then
    printf '  OK     matched repo → %s\n' "$kc"
  else
    printf '  MISSING ~/.kube/%s/dev (repo looks like runtime=%s)\n' "$runtime" "$runtime"
    printf '         Place DEV kubeconfig there, OR pick one of these that you already have:\n'
    list_available_kube_runtimes | sed 's/^/           ~/.kube\//' | sed 's|$|/dev|' || true
    missing=$((missing + 1))
  fi

  echo
  echo "Maven settings profile:"
  local settings="${HOME}/.m2/settings.xml"
  if [[ ! -f "$settings" ]]; then
    printf '  MISSING %s\n' "$settings"
    missing=$((missing + 1))
  elif [[ -n "$maven" ]] && grep -q "<id>${maven}</id>" "$settings" 2>/dev/null; then
    printf '  OK     profile id=%s in settings.xml\n' "$maven"
  elif [[ -n "$maven" ]]; then
    printf '  MISSING profile id=%s in %s\n' "$maven" "$settings"
    printf '         (name may differ — pass --maven-profile if needed)\n'
    missing=$((missing + 1))
  else
    printf '  SKIP   no maven profile to check\n'
  fi

  echo
  echo "Cluster reachability (optional probe):"
  if [[ -n "$kc" ]] && command -v kubectl >/dev/null 2>&1; then
    export http_proxy="${http_proxy:-http://webproxy.infra.backbase.cloud:8888}"
    export https_proxy="${https_proxy:-http://webproxy.infra.backbase.cloud:8888}"
    export no_proxy="${no_proxy:-localhost,127.0.0.1}"
    local tmp
    tmp="$(mktemp)"
    cp "$kc" "$tmp"
    if command -v kubelogin >/dev/null 2>&1; then
      KUBECONFIG="$tmp" kubelogin convert-kubeconfig -l azurecli >/dev/null 2>&1 || true
    fi
    if command -v yq >/dev/null 2>&1 && ! grep -q 'proxy-url:' "$tmp" 2>/dev/null; then
      yq -i '.clusters[0].cluster."proxy-url" = "http://webproxy.infra.backbase.cloud:8888"' "$tmp" 2>/dev/null || true
    fi
    if KUBECONFIG="$tmp" kubectl get svc -n backbase --request-timeout=20s >/dev/null 2>&1; then
      printf '  OK     can list services in namespace backbase\n'
    else
      printf '  WARN   cannot reach cluster yet — az login with AKS scope likely needed (agent will prompt)\n'
      warn_n=$((warn_n + 1))
    fi
    rm -f "$tmp"
  else
    printf '  SKIP   (fix kubeconfig / kubectl first)\n'
  fi

  echo
  if [[ "$missing" -gt 0 ]]; then
    log "RESULT: ${missing} missing prerequisite(s). Agent must ASK you to fix these before setup/run."
    return 1
  fi
  if [[ "$warn_n" -gt 0 ]]; then
    log "RESULT: mapping OK, with ${warn_n} warning(s). Agent may need az login — then continue."
    return 0
  fi
  log "RESULT: repo→cluster mapping OK. Agent can proceed with setup + run."
  return 0
}
