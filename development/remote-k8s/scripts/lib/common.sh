#!/usr/bin/env bash
set -euo pipefail

SKILL_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
TEMPLATES_DIR="${SKILL_ROOT}/templates"
STATE_ROOT="${BAAS_LOCAL_DEV_STATE:-${HOME}/.baas-local-dev}"

log()  { printf '[baas-local-dev] %s\n' "$*"; }
warn() { printf '[baas-local-dev] WARN: %s\n' "$*" >&2; }
die()  { printf '[baas-local-dev] ERROR: %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

expand_path() {
  local p="$1"
  [[ "$p" == ~* ]] && p="${p/#\~/$HOME}"
  printf '%s' "$p"
}

# Soft lookup — returns 1 if not found (never exit; safe inside $(...))
# Prefer nearest pom.xml / local-remote-k8s/profile.yaml; else nearest .git
find_repo_root_soft() {
  local dir="${1:-$PWD}" git_cand=""
  while [[ "$dir" != "/" ]]; do
    if [[ -f "$dir/pom.xml" || -f "$dir/local-remote-k8s/profile.yaml" ]]; then
      printf '%s' "$dir"
      return 0
    fi
    if [[ -z "$git_cand" && -d "$dir/.git" ]]; then
      git_cand="$dir"
    fi
    dir="$(dirname "$dir")"
  done
  if [[ -n "$git_cand" ]]; then
    printf '%s' "$git_cand"
    return 0
  fi
  return 1
}

find_repo_root() {
  local root
  if root="$(find_repo_root_soft "${1:-$PWD}")"; then
    printf '%s' "$root"
    return 0
  fi
  die "Could not find service repo root (pom.xml, local-remote-k8s/profile.yaml, or .git) from $PWD"
}

profile_file() {
  local root
  root="$(find_repo_root)"
  if [[ -f "$root/local-remote-k8s/profile.yaml" ]]; then
    printf '%s' "$root/local-remote-k8s/profile.yaml"
    return 0
  fi
  die "No local-remote-k8s/profile.yaml — run: baas-local-dev init"
}

profile_field() {
  local file="$1" query="$2" default="${3:-}"
  local value
  value="$(yq -r "$query // \"\"" "$file" 2>/dev/null || true)"
  if [[ -z "$value" || "$value" == "null" ]]; then
    printf '%s' "$default"
  else
    printf '%s' "$value"
  fi
}

state_dir() {
  local name
  name="$(profile_field "$(profile_file)" '.name' 'default')"
  printf '%s/%s' "$STATE_ROOT" "$name"
}

apply_proxy_env() {
  local file="$1"
  local proxy_http proxy_https
  proxy_http="$(profile_field "$file" '.environment.http_proxy' 'http://webproxy.infra.backbase.cloud:8888')"
  proxy_https="$(profile_field "$file" '.environment.https_proxy' "$proxy_http")"
  export http_proxy="$proxy_http" HTTP_PROXY="$proxy_http"
  export https_proxy="$proxy_https" HTTPS_PROXY="$proxy_https"
  export no_proxy="${no_proxy:-localhost,127.0.0.1}"
  export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1}"
}

prepare_kubeconfig() {
  local file="$1"
  local src dest name
  src="$(expand_path "$(profile_field "$file" '.environment.kubeconfig')")"
  [[ -n "$src" && -f "$src" ]] || die "kubeconfig not found: ${src:-<empty>}"
  name="$(profile_field "$file" '.name' 'default')"
  dest="$(state_dir)/kubeconfig.azurecli"
  mkdir -p "$(dirname "$dest")"
  cp "$src" "$dest"
  if command -v kubelogin >/dev/null 2>&1; then
    KUBECONFIG="$dest" kubelogin convert-kubeconfig -l azurecli >/dev/null 2>&1 || true
  fi
  local proxy
  proxy="$(profile_field "$file" '.environment.http_proxy')"
  if [[ -n "$proxy" ]] && command -v yq >/dev/null 2>&1; then
    if ! grep -q 'proxy-url:' "$dest" 2>/dev/null; then
      yq -i ".clusters[0].cluster.\"proxy-url\" = \"$proxy\"" "$dest" 2>/dev/null || true
    fi
  fi
  export KUBECONFIG="$dest"
}

ensure_cluster() {
  local file ns
  file="$(profile_file)"
  apply_proxy_env "$file"
  prepare_kubeconfig "$file"
  ns="$(profile_field "$file" '.environment.namespace' 'backbase')"
  export BAAS_NAMESPACE="$ns"
  if ! kubectl get svc -n "$ns" --request-timeout=25s >/dev/null 2>&1; then
    die "Cannot list services in namespace '${ns}'. Run az login for AKS scope, then retry."
  fi
}
