#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# Defaults map for known runtimes
runtime_defaults() {
  local runtime="$1"
  case "$runtime" in
    mar)
      echo "kubeconfig=~/.kube/mar/dev;maven=baas-mar;identity=https://identity.dev.mar.azure.backbaseservices.com"
      ;;
    bootcamp)
      echo "kubeconfig=~/.kube/bootcamp/dev;maven=baas-bootcamp;identity=https://identity.dev.bootcamp.azure.backbaseservices.com"
      ;;
    *)
      echo "kubeconfig=~/.kube/${runtime}/dev;maven=baas-${runtime};identity="
      ;;
  esac
}

render_compose() {
  local engine="$1" dest="$2"
  local src="${TEMPLATES_DIR}/docker-compose-${engine}.yml"
  [[ -f "$src" ]] || die "No compose template for engine=${engine} (${src})"
  cp "$src" "$dest"
}

resolve_jdbc() {
  # sets: JDBC_URL JDBC_USER JDBC_PASS JDBC_DRIVER
  local file="$1" engine="$2"
  local dbname
  dbname="$(profile_field "$file" '.database.jdbc.database' 'appdb')"
  case "$engine" in
    mssql)
      JDBC_USER="$(profile_field "$file" '.database.jdbc.username' 'sa')"
      JDBC_PASS="$(profile_field "$file" '.database.jdbc.password' 'MyPass@word')"
      JDBC_URL="jdbc:sqlserver://localhost:1433;databaseName=${dbname};encrypt=false;trustServerCertificate=true"
      JDBC_DRIVER="com.microsoft.sqlserver.jdbc.SQLServerDriver"
      ;;
    mysql)
      JDBC_USER="$(profile_field "$file" '.database.jdbc.username' 'root')"
      JDBC_PASS="$(profile_field "$file" '.database.jdbc.password' 'root')"
      JDBC_URL="jdbc:mysql://localhost:3306/${dbname}?useSSL=false&allowPublicKeyRetrieval=true"
      JDBC_DRIVER="com.mysql.cj.jdbc.Driver"
      ;;
    postgres)
      JDBC_USER="$(profile_field "$file" '.database.jdbc.username' 'postgres')"
      JDBC_PASS="$(profile_field "$file" '.database.jdbc.password' 'postgres')"
      JDBC_URL="jdbc:postgresql://localhost:5432/${dbname}"
      JDBC_DRIVER="org.postgresql.Driver"
      ;;
    oracle)
      JDBC_USER="$(profile_field "$file" '.database.jdbc.username' 'app')"
      JDBC_PASS="$(profile_field "$file" '.database.jdbc.password' 'YourPwd123')"
      JDBC_URL="jdbc:oracle:thin:@//localhost:1521/${dbname}"
      JDBC_DRIVER="oracle.jdbc.OracleDriver"
      ;;
    *)
      die "Unsupported db engine: ${engine}"
      ;;
  esac
}

generate_application_local() {
  local root="$1" file="$2"
  local dest="${root}/src/main/resources/application-local.yaml"
  local snippet="${root}/local-remote-k8s/discovery-snippet.yaml"
  local db_mode engine count idx name lport tc_port
  mkdir -p "$(dirname "$dest")" "${root}/local-remote-k8s"
  db_mode="$(profile_field "$file" '.database.mode' 'none')"
  engine="$(profile_field "$file" '.database.engine' 'mssql')"

  if [[ -f "$dest" ]]; then
    warn "application-local.yaml already exists — writing discovery fragment to local-remote-k8s/discovery-snippet.yaml only"
  fi

  tc_port="$(yq -r '.services[] | select(.name=="token-converter") | .local_port' "$file" | head -1)"
  [[ -n "$tc_port" && "$tc_port" != "null" ]] || tc_port="18081"

  {
    echo "# Generated / maintained for baas-local-remote-k8s — profile=local"
    echo "eureka:"
    echo "  client:"
    echo "    enabled: false"
    echo
    echo "server:"
    echo "  port: 8080"
    echo
    echo "management:"
    echo "  health:"
    echo "    jms:"
    echo "      enabled: false"
    echo "    redis:"
    echo "      enabled: false"
    echo
    echo "# DEV internal JWTs — keystore downloaded by start-port-forwards / baas-local-dev start"
    echo "sso:"
    echo "  jwt:"
    echo "    internal:"
    echo "      signature:"
    echo "        key:"
    echo "          type: VALUE"
    echo "          value: JWTSecretKeyDontUseInProduction!"
    echo "      consumer:"
    echo "        signature:"
    echo "          algorithm: RS256"
    echo "          key:"
    echo "            type: JKS"
    echo "            id: int-sig-key-id"
    echo "            alias: jwt-rsa"
    echo "            value: \${baas.local.keystore:file:./local-remote-k8s/.local/keystore_pub.p12}"
    echo "            password: \${baas.local.keystore-password:changeit}"
    echo "            alias-password: \${baas.local.keystore-password:changeit}"
    echo
    echo "spring:"
    if [[ "$db_mode" == "local" || "$db_mode" == "remote" ]]; then
      resolve_jdbc "$file" "$engine"
      echo "  datasource:"
      echo "    url: ${JDBC_URL}"
      echo "    username: ${JDBC_USER}"
      echo "    password: ${JDBC_PASS}"
      echo "    driver-class-name: ${JDBC_DRIVER}"
    fi
    echo "  cloud:"
    echo "    kubernetes:"
    echo "      enabled: false"
    echo "      discovery:"
    echo "        enabled: false"
    echo "      config:"
    echo "        enabled: false"
    echo "    discovery:"
    echo "      client:"
    echo "        simple:"
    echo "          order: 0"
    echo "          instances:"
    count="$(yq -r '.services | length' "$file")"
    local ac_port=""
    for ((idx=0; idx<count; idx++)); do
      name="$(yq -r ".services[$idx].name" "$file")"
      lport="$(yq -r ".services[$idx].local_port" "$file")"
      printf '            %s:\n              - uri: http://localhost:%s\n' "$name" "$lport"
      if [[ "$name" == "access-control" ]]; then
        ac_port="$lport"
      fi
    done
    if [[ -n "$ac_port" ]]; then
      printf '            localhost:\n              - uri: http://localhost:%s\n' "$ac_port"
    fi
    echo "    loadbalancer:"
    echo "      enabled: true"
    echo "      cache:"
    echo "        enabled: false"
    echo
    echo "backbase:"
    echo "  audit:"
    echo "    enabled: false"
    echo "  communication:"
    echo "    http:"
    echo "      access-token-uri: http://localhost:${tc_port}/oauth/token"
    echo "      client-id: \${BB_CLIENT_ID:bb}"
    echo "      client-secret: \${BB_CLIENT_SECRET:bb-secret}"
    echo "  security:"
    echo "    csrf:"
    echo "      enabled: false"
  } > "$snippet"

  if [[ ! -f "$dest" ]]; then
    cp "$snippet" "$dest"
    log "Created ${dest}"
  else
    log "Left existing ${dest}; merge from ${snippet} as needed"
  fi
}

cmd_init() {
  require_cmd yq
  local runtime="" maven="" db="none" engine="mssql" services="access-control,token-converter,edge"
  local start_port=18080 name="" identity="" runtime_set=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --runtime) runtime="$2"; runtime_set=1; shift 2 ;;
      --maven-profile) maven="$2"; shift 2 ;;
      --db) db="$2"; shift 2 ;;
      --db-engine) engine="$2"; shift 2 ;;
      --services) services="$2"; shift 2 ;;
      --start-port) start_port="$2"; shift 2 ;;
      --name) name="$2"; shift 2 ;;
      *) die "Unknown init flag: $1" ;;
    esac
  done

  local root defaults kube maven_default
  root="$(find_repo_root)"
  [[ -f "$root/pom.xml" ]] || warn "No pom.xml in ${root} — continuing anyway"

  # Auto-detect BaaS org/cluster from git remote / path unless --runtime was passed
  if [[ "$runtime_set" -eq 0 ]] && declare -F detect_runtime_from_repo >/dev/null 2>&1; then
    runtime="$(detect_runtime_from_repo)"
    if [[ -n "$runtime" ]]; then
      log "Auto-detected runtime from repo: ${runtime}"
    fi
  fi
  [[ -n "$runtime" ]] || die "Could not detect BaaS runtime. Pass --runtime <mar|bootcamp|eab|…> (maps to ~/.kube/<runtime>/dev)"

  defaults="$(runtime_defaults "$runtime")"
  kube="$(echo "$defaults" | sed -n 's/.*kubeconfig=\([^;]*\).*/\1/p')"
  maven_default="$(echo "$defaults" | sed -n 's/.*maven=\([^;]*\).*/\1/p')"
  identity="$(echo "$defaults" | sed -n 's/.*identity=\([^;]*\).*/\1/p')"
  # Prefer real file on disk (dev | aws/dev | aks/dev) when doctor helpers are loaded
  if declare -F resolve_kubeconfig_for_runtime >/dev/null 2>&1; then
    local resolved
    resolved="$(resolve_kubeconfig_for_runtime "$runtime")"
    if [[ -n "$resolved" ]]; then
      kube="${resolved/#$HOME/~}"
    fi
  fi
  [[ -n "$maven" ]] || maven="$maven_default"
  [[ -n "$name" ]] || name="${runtime}-$(basename "$root")"

  mkdir -p "${root}/local-remote-k8s"
  if [[ ! -f "${root}/local-remote-k8s/.gitignore" ]]; then
    printf '%s\n' '.local/' '.state/' >> "${root}/local-remote-k8s/.gitignore"
  fi

  local profile="${root}/local-remote-k8s/profile.yaml"
  if [[ -f "$profile" ]]; then
    warn "profile.yaml already exists — not overwriting (${profile})"
  else
    {
      echo "name: ${name}"
      echo "description: Local run of $(basename "$root") against ${runtime} DEV"
      echo "mode: port-forward"
      echo
      echo "environment:"
      echo "  kubeconfig: ${kube}"
      echo "  http_proxy: http://webproxy.infra.backbase.cloud:8888"
      echo "  https_proxy: http://webproxy.infra.backbase.cloud:8888"
      echo "  namespace: backbase"
      echo "  use_azurecli_login: true"
      echo
      echo "maven:"
      echo "  profile: ${maven}"
      echo "  spring_profile: local"
      echo
      echo "jwt:"
      echo "  download_pub_keystore: true"
      echo
      echo "database:"
      echo "  mode: ${db}"
      if [[ "$db" != "none" ]]; then
        echo "  engine: ${engine}"
        echo "  jdbc:"
        echo "    database: $(basename "$root" | tr '-' '_')"
      fi
      if [[ "$db" == "remote" ]]; then
        echo "  remote:"
        echo "    # service: <db-k8s-service-name>"
        echo "    local_port: 1433"
        echo "    remote_port: 1433"
      fi
      echo
      echo "services:"
      local IFS=',' svc port=$start_port
      for svc in $services; do
        svc="$(echo "$svc" | xargs)"
        [[ -n "$svc" ]] || continue
        echo "  - name: ${svc}"
        echo "    remote_port: 8080"
        echo "    local_port: ${port}"
        port=$((port + 1))
      done
      echo
      echo "identity:"
      echo "  base_url: ${identity}"
      echo "  realm: retail"
      echo "  client_id: bb-tooling-client"
      echo
      echo "checks: []"
    } > "$profile"
    log "Wrote ${profile}"
  fi

  if [[ "$db" == "local" ]]; then
    render_compose "$engine" "${root}/local-remote-k8s/docker-compose-db.yml"
    log "Wrote local-remote-k8s/docker-compose-db.yml (${engine})"
  fi

  generate_application_local "$root" "$profile"
  scaffold_repo_extras "$root" "$profile" "$runtime" "$maven" "$kube" "$identity"

  cat <<EOF

Setup complete for $(basename "$root") — same shape as exchange-integration local-remote-k8s.

Created / refreshed:
  local-remote-k8s/profile.yaml
  local-remote-k8s/start-port-forwards.sh | stop-port-forwards.sh | run-local.sh
  local-remote-k8s/.gitignore
  src/main/resources/application-local.yaml   (if missing)
  postman/*-remote-k8s.postman_collection.json
  postman/*-dev-local.postman_environment.json
  README.md section (if marker missing)
  .gitignore entries for .local/ .state/

Next:
  1) Review local-remote-k8s/profile.yaml (deps, ports, DB)
  2) Merge discovery into application-local.yaml if it already existed
  3) ./local-remote-k8s/start-port-forwards.sh
  4) baas-local-dev db start          # if database.mode=local|remote
  5) ./local-remote-k8s/run-local.sh
  6) Commit the generated files (not .local/ or .state/) so teammates get the setup

Maven profile: -P${maven}
Kubeconfig:    ${kube}
Database:      ${db}$([[ "$db" != none ]] && echo " (${engine})")
EOF
}

scaffold_repo_extras() {
  local root="$1" file="$2" runtime="$3" maven="$4" kube="$5" identity="$6"
  local svc_name runtime_label tc_port ac_port dest

  svc_name="$(basename "$root")"
  runtime_label="$(printf '%s' "$runtime" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')"
  tc_port="$(yq -r '.services[] | select(.name=="token-converter") | .local_port' "$file" | head -1)"
  ac_port="$(yq -r '.services[] | select(.name=="access-control") | .local_port' "$file" | head -1)"
  [[ -n "$tc_port" && "$tc_port" != "null" ]] || tc_port="18081"
  [[ -n "$ac_port" && "$ac_port" != "null" ]] || ac_port="18080"
  [[ -n "$identity" ]] || identity="https://identity.dev.${runtime}.azure.backbaseservices.com"

  # Wrapper scripts (delegate to installed baas-local-dev)
  for pair in \
    "start-port-forwards.sh:start-port-forwards.sh.tmpl" \
    "stop-port-forwards.sh:stop-port-forwards.sh.tmpl" \
    "run-local.sh:run-local.sh.tmpl"
  do
    dest="${root}/local-remote-k8s/${pair%%:*}"
    if [[ -f "$dest" ]]; then
      log "Keep existing ${dest}"
    else
      cp "${TEMPLATES_DIR}/${pair##*:}" "$dest"
      chmod +x "$dest"
      log "Wrote ${dest}"
    fi
  done

  if [[ ! -f "${root}/local-remote-k8s/.gitignore" ]]; then
    printf '%s\n' '.local/' '.state/' > "${root}/local-remote-k8s/.gitignore"
  fi

  # Root .gitignore
  local gi="${root}/.gitignore"
  touch "$gi"
  grep -qxF 'local-remote-k8s/.local/' "$gi" 2>/dev/null || echo 'local-remote-k8s/.local/' >> "$gi"
  grep -qxF 'local-remote-k8s/.state/' "$gi" 2>/dev/null || echo 'local-remote-k8s/.state/' >> "$gi"

  # Postman
  mkdir -p "${root}/postman"
  local coll="${root}/postman/${svc_name}-remote-k8s.postman_collection.json"
  local envf="${root}/postman/${runtime}-dev-local.postman_environment.json"
  if [[ ! -f "$coll" ]]; then
    sed \
      -e "s/__SERVICE_NAME__/${svc_name}/g" \
      -e "s/__RUNTIME_LABEL__/${runtime_label}/g" \
      -e "s/__AC_PORT__/${ac_port}/g" \
      -e "s/__TC_PORT__/${tc_port}/g" \
      "${TEMPLATES_DIR}/postman-collection.json.tmpl" > "$coll"
    log "Wrote ${coll}"
  else
    log "Keep existing ${coll}"
  fi
  if [[ ! -f "$envf" ]]; then
    sed \
      -e "s/__RUNTIME_LABEL__/${runtime_label}/g" \
      -e "s|__IDENTITY_BASE_URL__|${identity}|g" \
      -e "s/__TC_PORT__/${tc_port}/g" \
      "${TEMPLATES_DIR}/postman-environment.json.tmpl" > "$envf"
    log "Wrote ${envf}"
  else
    log "Keep existing ${envf}"
  fi

  # README section
  local readme="${root}/README.md"
  if [[ ! -f "$readme" ]]; then
    echo "# ${svc_name}" > "$readme"
  fi
  if grep -q 'baas-local-remote-k8s:end' "$readme" 2>/dev/null; then
    log "README already has remote-k8s section — skip"
  else
    {
      echo
      sed \
        -e "s/__RUNTIME_LABEL__/${runtime_label}/g" \
        -e "s/__MAVEN_PROFILE__/${maven}/g" \
        -e "s|__KUBECONFIG__|${kube}|g" \
        -e "s/__SERVICE_NAME__/${svc_name}/g" \
        -e "s/__RUNTIME__/${runtime}/g" \
        "${TEMPLATES_DIR}/README-section.md.tmpl"
    } >> "$readme"
    log "Appended remote-k8s section to README.md"
  fi
}
