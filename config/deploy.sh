#!/usr/bin/env bash
# ============================================================
#  VM 4대에 서비스 배포 (레포 루트에서 실행, VPN 연결 필요)
#
#   config/deploy.sh all        db → sentinel → app 순서로 전체 배포
#   config/deploy.sh db         db-1(MySQL·Redis 주) / db-2(복제·모니터링)
#   config/deploy.sh sentinel   Redis Sentinel 3개 (db-1, db-2, app-1)
#   config/deploy.sh app        백엔드 이미지 빌드 → app-1, app-2 에 전달·재시작 (한 대씩)
#   config/deploy.sh status     컨테이너·복제 상태 확인
#
#  접속은 ~/.ssh/config 의 gbchat-* 호스트 (terraform output -raw ssh_config) 사용.
#  비밀 값은 config/.env.prod (gitignore, 없으면 무작위로 생성)에만 있고,
#  서버에는 필요한 값만 SSH 표준입력으로 보냄 (명령줄 인자에 남기지 않음).
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."

# Windows 에서는 Git Bash 의 ssh 가 한글 사용자 폴더를 못 읽어 Windows OpenSSH 를 씀
if [[ -z "${SSH:-}" ]]; then
  if [[ -x /c/Windows/System32/OpenSSH/ssh.exe ]]; then SSH=/c/Windows/System32/OpenSSH/ssh.exe; else SSH=ssh; fi
fi
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15)
ENV_FILE=config/.env.prod
REMOTE=/opt/gbchat

log() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
run() { "$SSH" "${SSH_OPTS[@]}" "$1" "${@:2}"; }

# ---------- 비밀 값 ----------
rand() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-"$1"; }
# 없는 키만 무작위로 추가 (나중에 생긴 키도 기존 파일에 채워 넣음). 값은 출력하지 않음
ensure_secrets() ( # 서브셸: umask 가 스크립트 전체(보내는 설정 파일 권한)에 번지지 않게
  umask 077
  touch "$ENV_FILE"
  # 키:길이 (숫자가 아니면 그 값을 그대로 씀)
  for spec in MYSQL_ROOT_PASSWORD:32 DB_USERNAME:groupbuy DB_PASSWORD:32 REPL_PASSWORD:32 \
              REDIS_PASSWORD:32 JWT_SECRET:64 GRAFANA_ADMIN_PASSWORD:24 EXPORTER_PASSWORD:32; do
    k=${spec%%:*} n=${spec##*:}
    grep -q "^$k=" "$ENV_FILE" && continue
    if [[ $n =~ ^[0-9]+$ ]]; then echo "$k=$(rand "$n")" >> "$ENV_FILE"; else echo "$k=$n" >> "$ENV_FILE"; fi
    echo "  비밀 값 추가: $k" >&2
  done
)
secret() { grep "^$1=" "$ENV_FILE" | cut -d= -f2-; }
# 지정한 키만 골라 출력 (서버마다 필요한 값만 보냄)
env_subset() { local k; for k in "$@"; do grep "^$k=" "$ENV_FILE"; done; }

# ---------- 공통: 설정 파일 전달 ----------
# 설정 폴더를 새로 풀되, 서버에 이미 있는 역할별 .env 는 보존함.
# (전에는 통째로 지워서, db 배포 뒤 sentinel 배포가 같은 서버의 db/.env 를 지웠음.
#  돌던 컨테이너는 괜찮지만 다시 만들면 비밀번호가 빈 값이 됨 — destroy 후 재생성 때 발견)
push_config() { # host
  tar --exclude='config/.env*' --exclude='config/deploy.sh' --mode='u+rwX,go+rX,go-w' -czf - config |
    run "$1" "set -e; sudo mkdir -p $REMOTE; cd $REMOTE
      sudo rm -rf .envkeep; sudo install -d -m 700 .envkeep
      for f in \$(sudo find config -name .env 2>/dev/null); do sudo install -D -m 600 \"\$f\" \".envkeep/\$f\"; done
      sudo rm -rf config; sudo tar -xzf -
      if sudo test -d .envkeep/config; then sudo cp -a .envkeep/config/. config/; fi # .envkeep 은 root 전용이라 검사도 sudo
      sudo rm -rf .envkeep; sudo chown -R ubuntu:ubuntu config"
}
push_env() { # host role keys...
  local host=$1 role=$2; shift 2
  { env_subset "$@"; printf '%s\n' "${EXTRA_ENV[@]}"; } |
    run "$host" "umask 077 && cat > $REMOTE/config/$role/.env"
}
# 파일이 없을 때만 만듦 (Sentinel·Redis 가 바꿔 쓴 상태를 보존)
push_once() { # host path owner
  run "$1" "sudo test -f $2 && cat >/dev/null && echo '  유지: $2' || { sudo install -d -o $3 -g $3 \$(dirname $2) && sudo sh -c 'umask 077; cat > $2' && sudo chown $3:$3 $2 && echo '  생성: $2'; }"
}
redis_conf() { # replicaof-line
  sed -e "s|__REDIS_PASSWORD__|$(secret REDIS_PASSWORD)|g" -e "s|__REPLICAOF__|$1|" config/redis/redis.conf.tmpl
}
compose() { # host role args...
  run "$1" "cd $REMOTE/config/$2 && docker compose ${*:3}"
}
wait_healthy() { # host role service
  for _ in $(seq 1 60); do
    [[ $(run "$1" "docker inspect -f '{{.State.Health.Status}}' \$(cd $REMOTE/config/$2 && docker compose ps -q $3)" 2>/dev/null) == healthy ]] && { echo "  $1 $3 healthy"; return; }
    sleep 5
  done
  echo "  $1 $3 이 healthy 가 되지 않음" >&2; return 1
}

# ---------- db ----------
deploy_db() {
  EXTRA_ENV=()
  log "db-1: MySQL 주 서버 + Redis 주 서버"
  push_config gbchat-db-1
  push_env gbchat-db-1 db-1 MYSQL_ROOT_PASSWORD DB_USERNAME DB_PASSWORD REPL_PASSWORD EXPORTER_PASSWORD REDIS_PASSWORD
  redis_conf "" | push_once gbchat-db-1 $REMOTE/data/redis/redis.conf 999
  compose gbchat-db-1 db-1 up -d
  wait_healthy gbchat-db-1 db-1 mysql
  # 지표 수집 계정 (읽기 전용 권한). db-1 에서 만들면 복제로 db-2 에도 생김. 매번 비밀번호를 맞춤
  printf "CREATE USER IF NOT EXISTS 'exporter'@'127.0.0.1' IDENTIFIED BY '%s' WITH MAX_USER_CONNECTIONS 3; ALTER USER 'exporter'@'127.0.0.1' IDENTIFIED BY '%s'; GRANT PROCESS, REPLICATION CLIENT, SELECT ON *.* TO 'exporter'@'127.0.0.1';\n" "$(secret EXPORTER_PASSWORD)" "$(secret EXPORTER_PASSWORD)" |
    run gbchat-db-1 "cd $REMOTE/config/db-1 && docker compose exec -T mysql sh -c 'MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -uroot'" && echo "  지표 수집 계정 확인"

  log "db-2: MySQL 복제 + Redis 복제 + Prometheus·Grafana"
  push_config gbchat-db-2
  push_env gbchat-db-2 db-2 MYSQL_ROOT_PASSWORD GRAFANA_ADMIN_PASSWORD EXPORTER_PASSWORD REDIS_PASSWORD
  redis_conf "replicaof 10.10.2.11 6379" | push_once gbchat-db-2 $REMOTE/data/redis/redis.conf 999
  run gbchat-db-2 "sudo install -d -o 65534 -g 65534 $REMOTE/data/prometheus && sudo install -d -o 472 -g 472 $REMOTE/data/grafana"
  # Discord 웹훅: .env.prod 의 DISCORD_WEBHOOK_URL (직접 넣는 값, 자동 생성 안 함). 없으면 알림은 평가만 되고 전송되지 않음
  run gbchat-db-2 "sudo install -d -o 65534 -g 65534 $REMOTE/data/alertmanager/data && sudo install -d -m 700 -o 65534 -g 65534 $REMOTE/data/alertmanager/secrets"
  local hook; hook=$(secret DISCORD_WEBHOOK_URL || true)
  printf %s "$hook" | run gbchat-db-2 "sudo install -m 600 -o 65534 -g 65534 /dev/stdin $REMOTE/data/alertmanager/secrets/discord_webhook"
  # 생존 신호 ping 주소 (healthchecks.io). 없으면 빈 파일 → Watchdog 전송만 실패
  hook=$(secret HEALTHCHECK_PING_URL || true)
  printf %s "$hook" | run gbchat-db-2 "sudo install -m 600 -o 65534 -g 65534 /dev/stdin $REMOTE/data/alertmanager/secrets/healthcheck_ping_url"
  if [ -z "$hook" ]; then echo "  주의: HEALTHCHECK_PING_URL 이 비어 있어 생존 신호를 보내지 않음" >&2; fi
  hook=$(secret DISCORD_WEBHOOK_URL || true)
  if [ -z "$hook" ]; then echo "  주의: DISCORD_WEBHOOK_URL 이 비어 있어 알림이 전송되지 않음 (config/.env.prod 에 추가 후 다시 배포)" >&2; fi
  compose gbchat-db-2 db-2 up -d
  # 설정 파일은 배포 때마다 새로 풀려서(새 inode) 떠 있는 컨테이너는 옛 파일을 본다. 다시 마운트되게 재시작
  compose gbchat-db-2 db-2 restart prometheus grafana alertmanager
  wait_healthy gbchat-db-2 db-2 mysql

  log "db-2: MySQL 복제 연결 (처음 한 번) → 읽기 전용"
  # 복제 계정 비밀번호는 SQL 로 표준입력에만 실어 보냄
  printf "CHANGE REPLICATION SOURCE TO SOURCE_HOST='10.10.2.11', SOURCE_USER='repl', SOURCE_PASSWORD='%s', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1; START REPLICA;\n" "$(secret REPL_PASSWORD)" |
    run gbchat-db-2 "set -e; cd $REMOTE/config/db-2
      q() { docker compose exec -T mysql sh -c 'MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -uroot -N' ; }
      if echo 'SHOW REPLICA STATUS' | q | grep -q .; then cat >/dev/null; echo '  이미 복제 중'; else q; echo '  복제 연결함'; fi
      echo 'SET PERSIST super_read_only = ON' | q; echo '  읽기 전용 켬'"
}

# ---------- sentinel ----------
deploy_sentinel() {
  local host ip
  for pair in gbchat-db-1:10.10.2.11 gbchat-db-2:10.10.2.12 gbchat-app-1:10.10.1.11; do
    host=${pair%%:*} ip=${pair##*:}
    log "$host: Sentinel"
    push_config "$host"
    sed -e "s|__ANNOUNCE_IP__|$ip|" -e "s|__REDIS_PASSWORD__|$(secret REDIS_PASSWORD)|" config/sentinel/sentinel.conf.tmpl |
      push_once "$host" $REMOTE/data/sentinel/sentinel.conf 999
    compose "$host" sentinel up -d
  done
}

# ---------- app ----------
deploy_app() {
  local tag service_url
  # 커밋 안 한 수정이 있으면 그 내용의 해시를 붙임. '-dirty' 만 붙이면 두 번째 수정도 같은 태그가 되어
  # 서버가 '이미 있는 이미지'로 보고 새 이미지를 받지 않는다 (2026-12-05 장애 시험 중 발견)
  tag=$(git rev-parse --short HEAD)
  if ! git diff --quiet HEAD -- app || [[ -n $(git ls-files --others --exclude-standard app) ]]; then
    tag="$tag-dirty-$( { git diff HEAD -- app; git ls-files --others --exclude-standard app | xargs -r cat; } | sha1sum | cut -c1-8)"
  fi
  service_url=${SERVICE_URL:-$(cd terraform && terraform output -raw service_url 2>/dev/null || true)}
  [[ -n $service_url ]] || { echo "SERVICE_URL 을 알 수 없음 (terraform output service_url)" >&2; exit 1; }

  log "백엔드 이미지 빌드: groupbuy-chat-backend:$tag"
  docker build -q -f app/backend/Dockerfile -t "groupbuy-chat-backend:$tag" app

  # 한 대씩 교체해 서비스가 끊기지 않게 함 (LB 가 다른 한 대로 보냄)
  for n in 1 2; do
    local host=gbchat-app-$n
    log "$host: 이미지 전달 → 재시작"
    if run "$host" "docker image inspect groupbuy-chat-backend:$tag >/dev/null 2>&1"; then
      echo "  이미지 이미 있음"
    else
      docker save "groupbuy-chat-backend:$tag" | gzip -1 | run "$host" "gunzip | docker load -q"
    fi
    push_config "$host"
    EXTRA_ENV=("APP_IMAGE_TAG=$tag" "APP_HOSTNAME=$host" "CORS_ALLOWED_ORIGINS=$service_url")
    push_env "$host" app DB_USERNAME DB_PASSWORD REDIS_PASSWORD JWT_SECRET
    run "$host" "sudo install -d -o 999 -g 999 $REMOTE/data/uploads"
    # 예전에 MTU 1500 으로 만든 네트워크는 설정만 바꿔서는 안 바뀜 → 이 서버만 내렸다 올림 (다른 한 대는 계속 서비스)
    run "$host" "m=\$(docker network inspect gbchat_default -f '{{index .Options \"com.docker.network.driver.mtu\"}}' 2>/dev/null || echo none)
      if [ \"\$m\" != none ] && [ \"\$m\" != 1450 ]; then echo '  네트워크 MTU 1450 으로 다시 만듦'; cd $REMOTE/config/app && docker compose down; fi"
    compose "$host" app up -d
    for i in $(seq 1 60); do
      run "$host" "curl -sf -m 3 http://localhost:8080/actuator/health/readiness >/dev/null" && { echo "  ready (${i}회 확인)"; break; }
      [[ $i == 60 ]] && { echo "  $host 가 준비되지 않음 — 중단 (다른 한 대는 그대로 동작 중)" >&2; exit 1; }
      sleep 5
    done
  done
}

# ---------- 상태 ----------
status() {
  for h in gbchat-db-1 gbchat-db-2 gbchat-app-1 gbchat-app-2; do
    log "$h"
    run "$h" "docker ps --format '  {{.Names}}\t{{.Status}}'"
  done
  log "MySQL 복제 (db-2)"
  run gbchat-db-2 "cd $REMOTE/config/db-2 && docker compose exec -T mysql sh -c 'MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -uroot -e \"SHOW REPLICA STATUS\\G\"' | grep -E 'Replica_(IO|SQL)_Running:|Seconds_Behind_Source|Last_(IO_)?Error:'"
  log "Redis Sentinel (app-1 기준)"
  run gbchat-app-1 "docker exec gbchat-sentinel-sentinel-1 redis-cli -p 26379 sentinel master gbchat | paste - - | grep -E '^(ip|port|flags|num-slaves|num-other-sentinels|quorum)\s'"
}

ensure_secrets
case "${1:-}" in
  all) deploy_db; deploy_sentinel; deploy_app; status ;;
  db) deploy_db ;;
  sentinel) deploy_sentinel ;;
  app) deploy_app ;;
  status) status ;;
  *) sed -n '3,9p' "$0"; exit 1 ;;
esac
