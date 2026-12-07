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
#  MySQL 주 서버 전환 (docs/RUNBOOK-mysql-failover.md):
#   config/deploy.sh db-promote     주 서버 장애 시 복제 서버를 주 서버로 올리고 앱을 그쪽으로 돌림
#   config/deploy.sh db-rejoin      옛 주 서버를 새 주 서버의 복제로 다시 붙임 (잃은 쓰기가 있으면 멈추고 보고)
#   config/deploy.sh db-switchover  계획된 역할 교체 (쓰기를 잠깐 막고 따라잡은 뒤 바꿈, 손실 없음)
#
#  백업·복구:
#   config/deploy.sh backup                       MySQL 전체 덤프 → 노트북(BACKUP_LOCAL)과 db-2 에 저장
#   CONFIRM=gbchat-db-2 config/deploy.sh db-rebuild
#        복제에서 떨어진(detached)·멈춘(down) 서버를 주 서버 백업으로 다시 만들어 복제로 붙임.
#        옛 데이터 폴더는 지우지 않고 mysql.old-<시각> 으로 이름만 바꿈. BACKUP=파일 로 기존 백업 지정 가능
#   (자동 백업은 db-2 의 systemd 타이머가 매일 04:00, config/backup)
#
#  시점 복구 (실수로 지운 데이터, 노트북 Docker 필요, 운영 DB 는 마지막 단계에서만 씀):
#   [PITR_TABLE=db.table] config/deploy.sh pitr-fetch   최근 백업 + 주 서버 binlog 를 가져와 트랜잭션 목록 표시
#   STOP_GTID=… RESTORE_TABLE=db.table RESTORE_WHERE='…' config/deploy.sh pitr
#        임시 MySQL 에서 STOP_GTID 직전 상태를 만들어 조건에 맞는 행을 파일로 뽑음
#   CONFIRM=<주 서버> PITR_FILE=… config/deploy.sh pitr-apply   그 행을 주 서버에 INSERT IGNORE
#   config/deploy.sh db-checksum > f      앱 DB 테이블별 행 수·체크섬 (전체 재생성 전에 남김)
#   config/deploy.sh uploads-backup        앱 서버별 업로드 파일을 노트북으로
#   BACKUP_FILE=… EXPECT=f UPLOADS="묶음1 묶음2" CONFIRM=<주 서버> config/deploy.sh restore-full
#                                          새로 만든 클러스터(db·sentinel 배포 뒤, app 전)에 백업 넣기
#
#  보안 (시나리오 S4):
#   config/deploy.sh egress-monitor                 앱 서버에 외부 통신 감시 설치 (deploy.sh app 도 설치)
#   CONFIRM=DB_PASSWORD config/deploy.sh rotate-secret DB_PASSWORD   무중단 교체 (MySQL 이중 비밀번호)
#   CONFIRM=JWT_SECRET  config/deploy.sh rotate-secret JWT_SECRET    기존 로그인 모두 무효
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
  # 이 함수는 db-1 이 주 서버라고 가정함. 전환 뒤(db-2 가 주)에 돌리면 복제 방향이 꼬이므로 막음
  case $(db_state gbchat-db-2 db-2) in
    primary) echo "db-2 가 MySQL 주 서버임. 먼저 'deploy.sh db-switchover' 로 db-1 을 주 서버로 되돌린 뒤 배포" >&2; exit 1 ;;
    # 아래 복제 연결은 '복제 설정이 없으면 붙임' 이라, 잃은 쓰기가 남은 서버를 그대로 붙여 두 서버 데이터가 조용히 어긋남
    detached) echo "db-2 MySQL 이 복제에서 떨어진 상태(detached)임. db-1 백업으로 다시 만든 뒤 배포 (docs/RUNBOOK-mysql-failover.md 2절)" >&2; exit 1 ;;
  esac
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

  log "db-2: 매일 MySQL 전체 백업 (systemd 타이머, config/backup)"
  # 아직 성공 기록이 없으면 한 번 바로 실행 (BackupStale 알림이 첫날부터 의미 있게)
  run gbchat-db-2 "set -e; cd $REMOTE/config/backup
    sudo install -m 644 gbchat-backup.service gbchat-backup.timer /etc/systemd/system/
    sudo systemctl daemon-reload && sudo systemctl enable --now gbchat-backup.timer >/dev/null 2>&1
    if ! sudo test -f /var/lib/prometheus/node-exporter/gbchat_backup.prom; then sudo systemctl start gbchat-backup.service; fi
    echo \"  다음 실행: \$(systemctl show gbchat-backup.timer -p NextElapseUSecRealtime --value)\""

  log "db-2: 업로드 이미지 공유 디렉터리 (NFS)"
  nfs_server
}

# ---------- 업로드 이미지 공유 (NFS) ----------
# 앱은 이미지를 로컬 디렉터리(STORAGE_DIR)에 저장한다. 앱 서버마다 따로 두면 LB 가 다른 서버로 보낸 요청은 404
# (2026-12-06 확인: 이미지 6개 모두 두 번에 한 번 404). db-2 에 한 곳을 두고 앱 두 대가 NFSv4 로 마운트한다.
# db-2 를 고른 이유: 할당량 안에서 추가 VM 없이, 이미 모니터링·백업을 맡은 서버. 대신 db-2 가 죽으면 이미지 업로드·조회만 실패
# (soft 마운트라 앱 요청이 멈춰 쌓이지 않고 오류로 끝남). 포트는 2049 하나(NFSv4), ACL 은 web 서브넷에서만 허용
NFS_SERVER=10.10.2.12
SHARED_UPLOADS=$REMOTE/data/shared-uploads
nfs_server() {
  run gbchat-db-2 "set -e
    dpkg -s nfs-kernel-server >/dev/null 2>&1 || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q nfs-kernel-server >/dev/null
    sudo install -d -o 999 -g 999 $SHARED_UPLOADS
    sudo install -d -m 755 /etc/exports.d # Ubuntu 기본 이미지에는 없음 (2026-12-07 재생성 때 발견)
    echo '$SHARED_UPLOADS 10.10.1.0/24(rw,sync,no_subtree_check,root_squash)' | sudo tee /etc/exports.d/gbchat.exports >/dev/null
    sudo systemctl enable --now nfs-server >/dev/null 2>&1
    sudo exportfs -ra
    echo \"  공유: \$(sudo exportfs -v | grep -c $SHARED_UPLOADS)개, 파일 \$(sudo find $SHARED_UPLOADS -type f | wc -l)개\""
}
nfs_client() { # host — 앱 컨테이너보다 먼저 마운트돼 있어야 함 (컨테이너는 시작 때의 디렉터리를 봄)
  local dir=$REMOTE/data/uploads
  run "$1" "set -e
    dpkg -s nfs-common >/dev/null 2>&1 || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q nfs-common >/dev/null
    sudo install -d -o 999 -g 999 $dir
    # 부팅 때 docker 보다 먼저. nofail: db-2 가 없어도 서버는 부팅됨(그때는 UploadsNotShared 알림)
    grep -q ' $dir nfs4 ' /etc/fstab || echo '$NFS_SERVER:$SHARED_UPLOADS $dir nfs4 rw,soft,timeo=20,retrans=2,_netdev,nofail,x-systemd.before=docker.service 0 0' | sudo tee -a /etc/fstab >/dev/null
    if ! findmnt -n -t nfs4 $dir >/dev/null; then
      # 로컬에 파일이 남아 있으면 마운트가 가려 버림 → 먼저 공유 디렉터리로 옮겨야 함
      if [ -n \"\$(sudo find $dir -type f | head -1)\" ]; then echo '  $dir 에 로컬 파일이 있음: 공유 디렉터리로 옮긴 뒤 다시 배포' >&2; exit 1; fi
      sudo systemctl daemon-reload; sudo mount $dir
      # 이미 떠 있는 앱은 마운트 전 디렉터리를 보고 있음 → 다시 시작해야 공유 디렉터리를 봄
      c=\$(docker ps -qf name=backend); if [ -n \"\$c\" ]; then docker restart \$c >/dev/null; echo '  앱 컨테이너 다시 시작 (공유 디렉터리 반영)'; fi
    fi
    findmnt -n -o SOURCE,FSTYPE $dir | sed 's/^/  업로드 공유: /'"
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
    # web 서브넷은 외부 https 를 막아 Docker Hub 에서 받을 수 없음(S4). 같은 이미지를 db-1 에서 옮겨 줌
    # (2026-12-07 재생성 때 발견: 옛 app-1 에는 차단 전에 받아 둔 이미지가 있어 드러나지 않았음)
    if [[ $host == gbchat-app-* ]] && ! run "$host" "docker image inspect redis:7-alpine >/dev/null 2>&1"; then
      echo "  redis:7-alpine 을 gbchat-db-1 에서 옮김"
      run gbchat-db-1 "docker save redis:7-alpine | gzip -1" | run "$host" "gunzip | docker load -q"
    fi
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
  local db_host; db_host=$(db_primary_ip) # 지금 쓰기를 받는 MySQL (전환 뒤에는 db-2)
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
    # 관리 포트 8081 은 새 이미지를 올리는 이 단계에서만 .env 에 넣는다 (이미지와 포트가 항상 함께 바뀜, compose.yml 주석)
    EXTRA_ENV=("APP_IMAGE_TAG=$tag" "APP_HOSTNAME=$host" "CORS_ALLOWED_ORIGINS=$service_url" "DB_HOST=$db_host" "MANAGEMENT_SERVER_PORT=8081")
    push_env "$host" app DB_USERNAME DB_PASSWORD REDIS_PASSWORD JWT_SECRET
    nfs_client "$host"
    # 예전에 MTU 1500 으로 만든 네트워크는 설정만 바꿔서는 안 바뀜 → 이 서버만 내렸다 올림 (다른 한 대는 계속 서비스)
    run "$host" "m=\$(docker network inspect gbchat_default -f '{{index .Options \"com.docker.network.driver.mtu\"}}' 2>/dev/null || echo none)
      if [ \"\$m\" != none ] && [ \"\$m\" != 1450 ]; then echo '  네트워크 MTU 1450 으로 다시 만듦'; cd $REMOTE/config/app && docker compose down; fi"
    compose "$host" app up -d
    for i in $(seq 1 60); do
      app_ready "$host" && { echo "  ready (${i}회 확인)"; break; }
      [[ $i == 60 ]] && { echo "  $host 가 준비되지 않음 — 중단 (다른 한 대는 그대로 동작 중)" >&2; exit 1; }
      sleep 5
    done
    install_egress_monitor "$host"
  done
}

# ---------- MySQL 주 서버 전환 ----------
DB_NODES=(gbchat-db-1:db-1:10.10.2.11 gbchat-db-2:db-2:10.10.2.12)
sql() { # host role [mysql 옵션] — SQL 은 표준입력, root 로 실행 (비밀번호는 컨테이너 환경변수). 기본은 값만(-N)
  run "$1" "cd $REMOTE/config/$2 && docker compose exec -T mysql sh -c 'MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -uroot -B ${3:--N}'"
}
# primary(쓰기 가능) / replica(읽기 전용 + 복제 원본이 설정됨) / detached(읽기 전용인데 복제 설정 없음:
# db-rejoin 이 잃은 쓰기를 발견해 멈춘 서버. 승격·복제 연결 대상이 아님) / down(서버는 닿는데 MySQL 이 안 뜸) / unreachable(서버에 닿지 않음)
# replica 는 복제 스레드가 멈춰 있어도(주 서버가 죽어 연결 재시도 중) replica 다. 승격 대상이어야 하기 때문
db_state() { # host role
  run "$1" true 2>/dev/null || { echo unreachable; return; }
  local out ro src
  out=$(echo 'SELECT @@read_only, (SELECT COUNT(*) FROM performance_schema.replication_connection_configuration)' | sql "$1" "$2" 2>/dev/null) || { echo down; return; }
  read -r ro src <<<"$out"
  if [[ $ro == 0 ]]; then echo primary
  elif [[ $src -gt 0 ]]; then echo replica
  else echo detached; fi
}
db_primary_ip() {
  local n h r ip found=()
  for n in "${DB_NODES[@]}"; do
    IFS=: read -r h r ip <<<"$n"
    [[ $(db_state "$h" "$r") == primary ]] && found+=("$ip")
  done
  if [[ ${#found[@]} != 1 ]]; then
    echo "쓰기 가능한 MySQL 이 ${#found[@]}개임 (정확히 1개여야 함): ${found[*]:-없음}" >&2; return 1
  fi
  echo "${found[0]}"
}
# 앱 준비 확인. 관리 포트 분리(8081) 전환 중에는 이미지와 관리 포트 조합이 섞일 수 있어 세 경로를 모두 받는다.
#   새 이미지: 8080 /readyz (관리 포트와 무관)
#   옛 이미지 + 관리 포트 8080: 8080 /actuator/health/readiness  (지금 운영)
#   옛 이미지 + 관리 포트 8081: 8081 /actuator/health/readiness  (정상 절차로는 생기지 않음. 손으로 .env 를 고친 경우 대비)
# 이것이 없으면 옛 이미지가 도는 동안 db-promote·db-switchover 가 앱마다 120초 기다린 뒤 실패함 (외부 검토 지적).
# 전환을 마치면(docs/RUNBOOK-mgmt-port-switch.md 7단계) 뒤의 두 경로를 지운다.
app_ready() { # host
  run "$1" "curl -sf -m 3 http://localhost:8080/readyz >/dev/null ||
    curl -sf -m 3 http://localhost:8080/actuator/health/readiness >/dev/null ||
    curl -sf -m 3 http://localhost:8081/actuator/health/readiness >/dev/null"
}
# 앱 두 대의 DB_HOST 를 바꾸고 다시 만듦 (DB 가 이미 멈춘 상황이라 두 대를 동시에)
repoint_apps() { # ip
  local n pids=()
  for n in 1 2; do
    run gbchat-app-$n "sed -i 's/^DB_HOST=.*/DB_HOST=$1/' $REMOTE/config/app/.env && grep -q '^DB_HOST=$1\$' $REMOTE/config/app/.env && cd $REMOTE/config/app && docker compose up -d 2>&1 | grep -v '^ *Container.*Running' || true" &
    pids+=($!)
  done
  wait "${pids[@]}"
  for n in 1 2; do
    for i in $(seq 1 60); do
      app_ready gbchat-app-$n && { echo "  app-$n ready ($1)"; break; }
      [[ $i == 60 ]] && { echo "  app-$n 가 준비되지 않음" >&2; return 1; }
      sleep 2
    done
  done
}
repl_source() { # ip — 복제 원본 지정 SQL (비밀번호는 표준입력으로만)
  printf "CHANGE REPLICATION SOURCE TO SOURCE_HOST='%s', SOURCE_USER='repl', SOURCE_PASSWORD='%s', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1; START REPLICA;\n" "$1" "$(secret REPL_PASSWORD)"
}
replica_field() { # host role field
  echo 'SHOW REPLICA STATUS\G' | sql "$1" "$2" -s | sed -n "s/^ *$3: //p"
}
# 두 노드의 현재 역할을 전역 변수로: P(주) R(복제) O(그 밖)
read_roles() {
  P=() R=() O=()
  local n st h r ip
  for n in "${DB_NODES[@]}"; do
    IFS=: read -r h r ip <<<"$n"; st=$(db_state "$h" "$r")
    echo "  $h ($ip): $st"
    case $st in primary) P=("$h" "$r" "$ip") ;; replica) R=("$h" "$r" "$ip") ;; *) O=("$h" "$r" "$ip" "$st") ;; esac
  done
}

db_promote() {
  local t0; t0=$(date +%s)
  log "MySQL 상태"
  read_roles
  if [[ ${#P[@]} -gt 0 ]]; then
    echo "주 서버(${P[0]})가 살아 있어 승격하지 않음. 계획된 교체는 db-switchover" >&2; exit 1
  fi
  # detached 서버는 그동안의 쓰기를 따라오지 않았으므로 승격하면 그 사이 데이터를 모두 잃음 → 승격 대상에서 뺌
  [[ ${#R[@]} -gt 0 ]] || { echo "승격할 복제 서버가 없음 (detached 서버는 승격하지 않음. 백업으로 복구)" >&2; exit 1; }
  if [[ ${O[3]:-} == unreachable && ${FORCE:-} != 1 ]]; then
    # 서버에 닿지 않으면 MySQL 이 정말 멈췄는지 알 수 없음 (네트워크만 끊겼으면 두 곳에서 쓰기가 일어날 수 있음)
    echo "${O[0]} 에 닿지 않아 MySQL 이 멈췄는지 확인할 수 없음. 콘솔에서 멈춘 것을 확인했으면 FORCE=1 로 다시 실행" >&2; exit 1
  fi
  log "${R[0]}: 받아 둔 복제 로그를 모두 적용 → 주 서버로 승격"
  echo 'STOP REPLICA IO_THREAD' | sql "${R[0]}" "${R[1]}"
  for i in $(seq 1 60); do
    [[ $(replica_field "${R[0]}" "${R[1]}" Replica_SQL_Running_State) == *'read all relay log'* ]] && break
    [[ $i == 60 ]] && { echo "  60초 안에 복제 로그 적용이 끝나지 않음 — 중단 (복제 서버는 IO 스레드만 멈춘 상태)" >&2; exit 1; }
    sleep 1
  done
  echo "STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF; SELECT @@gtid_executed;" |
    sql "${R[0]}" "${R[1]}" | tr -d '\n' | sed 's/^/  승격 완료. 적용된 GTID: /'; echo
  log "앱 → ${R[2]}"
  repoint_apps "${R[2]}"
  echo "  걸린 시간: $(( $(date +%s) - t0 ))초"
  echo "  다음: 옛 주 서버(${O[0]:-?}) 를 고친 뒤 'deploy.sh db-rejoin'"
}

db_rejoin() {
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
  if [[ ${#O[@]} == 0 ]]; then
    [[ ${#R[@]} -gt 0 ]] && { echo "이미 ${R[0]} 가 복제 서버임"; exit 0; }
    echo "다시 붙일 서버가 없음" >&2; exit 1
  fi
  [[ ${O[3]} == unreachable ]] && { echo "${O[0]} 에 닿지 않음" >&2; exit 1; }
  # 앱이 새 주 서버를 보고 있는지 먼저 확인 (옛 주 서버로 쓰기가 들어가면 안 됨)
  local n
  for n in 1 2; do
    run gbchat-app-$n "grep -q '^DB_HOST=${P[2]}\$' $REMOTE/config/app/.env" || { echo "app-$n 가 아직 ${P[2]} 를 보지 않음 — 중단" >&2; exit 1; }
  done
  log "${O[0]}: MySQL 시작 → 바로 읽기 전용"
  compose "${O[0]}" "${O[1]}" up -d mysql
  wait_healthy "${O[0]}" "${O[1]}" mysql
  echo 'SET PERSIST super_read_only = ON' | sql "${O[0]}" "${O[1]}"
  log "옛 주 서버에만 있는 쓰기 확인 (= 전환 때 잃은 데이터, RPO)"
  local pset errant
  pset=$(echo 'SELECT @@gtid_executed' | sql "${P[0]}" "${P[1]}" | tr -d '\n')
  errant=$(echo "SELECT GTID_SUBTRACT(@@gtid_executed, '$pset')" | sql "${O[0]}" "${O[1]}" | tr -d '\n')
  if [[ -n $errant ]]; then
    echo "  옛 주 서버에만 있는 트랜잭션: $errant" >&2
    echo "  이 서버는 그대로 복제로 붙일 수 없음. 새 주 서버의 백업으로 다시 만들어야 함 (읽기 전용으로 둔 채 중단)" >&2
    exit 1
  fi
  echo "  없음 (잃은 쓰기 0)"
  log "${O[0]} → ${P[2]} 복제 연결"
  repl_source "${P[2]}" | sql "${O[0]}" "${O[1]}"
  sleep 3
  echo "  IO $(replica_field "${O[0]}" "${O[1]}" Replica_IO_Running) / SQL $(replica_field "${O[0]}" "${O[1]}" Replica_SQL_Running) / 지연 $(replica_field "${O[0]}" "${O[1]}" Seconds_Behind_Source)초"
}

db_switchover() {
  local t0
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 && ${#R[@]} -gt 0 ]] || { echo "주 서버와 복제 서버가 모두 정상이어야 함" >&2; exit 1; }
  [[ $(replica_field "${R[0]}" "${R[1]}" Replica_SQL_Running) == Yes && $(replica_field "${R[0]}" "${R[1]}" Replica_IO_Running) == Yes ]] ||
    { echo "${R[0]} 복제가 멈춰 있음" >&2; exit 1; }
  t0=$(date +%s)
  log "${P[0]}: 쓰기 막음 → ${R[0]} 가 따라잡을 때까지 대기"
  echo 'SET PERSIST super_read_only = ON' | sql "${P[0]}" "${P[1]}"
  local pset; pset=$(echo 'SELECT @@gtid_executed' | sql "${P[0]}" "${P[1]}" | tr -d '\n')
  if [[ $(echo "SELECT WAIT_FOR_EXECUTED_GTID_SET('$pset', 30)" | sql "${R[0]}" "${R[1]}") != 0 ]]; then
    echo 'SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF' | sql "${P[0]}" "${P[1]}"
    echo "  30초 안에 따라잡지 못해 취소 (${P[0]} 쓰기 다시 허용)" >&2; exit 1
  fi
  log "역할 교체: ${R[0]} 주 서버, ${P[0]} 복제"
  echo "STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF;" | sql "${R[0]}" "${R[1]}"
  repl_source "${R[2]}" | sql "${P[0]}" "${P[1]}"
  log "앱 → ${R[2]}"
  repoint_apps "${R[2]}"
  echo "  쓰기가 막혀 있던 시간: $(( $(date +%s) - t0 ))초"
  sleep 2
  echo "  ${P[0]} 복제: IO $(replica_field "${P[0]}" "${P[1]}" Replica_IO_Running) / SQL $(replica_field "${P[0]}" "${P[1]}" Replica_SQL_Running)"
}

# ---------- 백업·복구 ----------
BACKUP_LOCAL=${BACKUP_LOCAL:-$HOME/Documents/groupbuy-chat-backups}
# 전체 덤프. 정상 복제 서버가 있으면 거기서(주 서버 부담 없음), 없으면 주 서버에서 뜸.
# --set-gtid-purged=ON: 이 덤프로 만든 서버가 어디서부터 복제를 이어받을지 GTID 로 알 수 있음
# 노트북(VPC 밖 사본)과 db-2 두 곳에 두고 체크섬으로 확인. 마지막 줄에 만든 파일 경로를 출력
backup() {
  local src name file t0 sum_l sum_r
  t0=$(date +%s)
  log "MySQL 상태" >&2
  read_roles >&2
  src=("${P[@]}")
  if [[ ${#R[@]} -gt 0 && $(replica_field "${R[0]}" "${R[1]}" Replica_SQL_Running) == Yes ]]; then src=("${R[@]}"); fi
  [[ ${#src[@]} -gt 0 ]] || { echo "덤프를 뜰 서버가 없음" >&2; exit 1; }
  name="gbchat-$(date +%Y%m%d-%H%M%S)-${src[1]}.sql.gz"
  ( umask 077; mkdir -p "$BACKUP_LOCAL" )
  file="$BACKUP_LOCAL/$name"
  log "${src[0]} 에서 전체 덤프 → $file" >&2
  run "${src[0]}" "cd $REMOTE/config/${src[1]} && docker compose exec -T mysql sh -c 'MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysqldump -uroot --all-databases --single-transaction --triggers --routines --events --set-gtid-purged=ON --flush-privileges'" |
    ( umask 077; gzip > "$file" )
  # 끝까지 써졌는지 (mysqldump 는 마지막 줄에 완료 표시를 남김)
  [[ $(gzip -dc "$file" | tail -1) == '-- Dump completed'* ]] || { echo "  덤프가 끝까지 써지지 않음: $file" >&2; exit 1; }
  sum_l=$(sha256sum "$file" | cut -d' ' -f1)
  run gbchat-db-2 "sudo install -d -m 700 $REMOTE/backup && sudo sh -c 'umask 077; cat > $REMOTE/backup/$name'" < "$file"
  sum_r=$(run gbchat-db-2 "sudo sha256sum $REMOTE/backup/$name" | cut -d' ' -f1)
  [[ $sum_l == "$sum_r" ]] || { echo "  db-2 사본 체크섬이 다름" >&2; exit 1; }
  echo "$sum_l  $name" > "$file.sha256"
  echo "  $(du -h "$file" | cut -f1), $(( $(date +%s) - t0 ))초, 사본: gbchat-db-2:$REMOTE/backup/$name (체크섬 일치)" >&2
  echo "$file"
}

db_rebuild() {
  local t0 t file old pset errant ts
  t0=$(date +%s); t=$t0
  step() { echo "  ($(( $(date +%s) - t ))초)"; t=$(date +%s); }
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
  [[ ${#R[@]} == 0 ]] || { echo "이미 복제 서버(${R[0]})가 있음. 다시 만들 대상이 아님" >&2; exit 1; }
  [[ ${O[3]:-} == detached || ${O[3]:-} == down ]] || { echo "다시 만들 대상(detached 또는 down)이 없음" >&2; exit 1; }
  # 데이터 폴더를 갈아 끼우는 작업이라 대상 이름을 직접 적어야 실행
  [[ ${CONFIRM:-} == "${O[0]}" ]] || { echo "대상 ${O[0]}(${O[3]}) 의 MySQL 데이터를 새로 만듦. 맞으면 CONFIRM=${O[0]} 로 다시 실행" >&2; exit 1; }

  if [[ -n ${BACKUP:-} ]]; then file=$BACKUP; else log "주 서버 백업"; file=$(backup); fi
  [[ -s $file ]] || { echo "백업 파일이 없음: $file" >&2; exit 1; }
  step

  ts=$(date +%Y%m%d-%H%M%S); old="$REMOTE/data/mysql.old-$ts"
  log "${O[0]}: MySQL 멈춤 → 옛 데이터 폴더를 $old 로 옮김 (지우지 않음)"
  compose "${O[0]}" "${O[1]}" stop mysql
  run "${O[0]}" "sudo test ! -e $old && sudo mv $REMOTE/data/mysql $old"
  echo "  실패 시 되돌리기: ssh ${O[0]} 'cd $REMOTE/config/${O[1]} && docker compose stop mysql && sudo mv $REMOTE/data/mysql $REMOTE/data/mysql.failed-$ts && sudo mv $old $REMOTE/data/mysql && docker compose up -d mysql'"
  step

  log "${O[0]}: 빈 데이터 폴더로 MySQL 새로 초기화"
  compose "${O[0]}" "${O[1]}" up -d --force-recreate --no-deps mysql
  wait_healthy "${O[0]}" "${O[1]}" mysql
  step

  log "${O[0]}: 백업 불러오기 ($(basename "$file"))"
  # 새 서버의 GTID 를 비워야 덤프의 GTID_PURGED 를 받을 수 있음
  echo 'RESET BINARY LOGS AND GTIDS' | sql "${O[0]}" "${O[1]}"
  gzip -dc "$file" | sql "${O[0]}" "${O[1]}"
  step

  log "${O[0]} → ${P[2]} 복제 연결 → 읽기 전용"
  repl_source "${P[2]}" | sql "${O[0]}" "${O[1]}"
  echo 'SET PERSIST super_read_only = ON' | sql "${O[0]}" "${O[1]}"
  pset=$(echo 'SELECT @@gtid_executed' | sql "${P[0]}" "${P[1]}" | tr -d '\n')
  if [[ $(echo "SELECT WAIT_FOR_EXECUTED_GTID_SET('$pset', 120)" | sql "${O[0]}" "${O[1]}") != 0 ]]; then
    echo "  120초 안에 주 서버를 따라잡지 못함 (복제 상태 확인 필요)" >&2; exit 1
  fi
  errant=$(echo "SELECT GTID_SUBTRACT(@@gtid_executed, '$pset')" | sql "${O[0]}" "${O[1]}" | tr -d '\n')
  [[ -z $errant ]] || { echo "  새 서버에만 있는 트랜잭션이 있음: $errant" >&2; exit 1; }
  echo "  IO $(replica_field "${O[0]}" "${O[1]}" Replica_IO_Running) / SQL $(replica_field "${O[0]}" "${O[1]}" Replica_SQL_Running) / 지연 $(replica_field "${O[0]}" "${O[1]}" Seconds_Behind_Source)초, 주 서버에 없는 트랜잭션 0"
  step
  echo "  전체 걸린 시간: $(( $(date +%s) - t0 ))초. 옛 데이터: ${O[0]}:$old"
}

# ---------- 시점 복구 (PITR) — 실제 복구는 노트북 Docker 에서 (config/pitr.sh) ----------
PITR_DIR=${PITR_DIR:-$BACKUP_LOCAL/pitr}
# 최근 전체 백업(db-2) + 주 서버 binlog 를 노트북으로 가져와 트랜잭션 목록을 보여 줌
pitr_fetch() {
  local t0 b f size want purged
  t0=$(date +%s)
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
  ( umask 077; mkdir -p "$PITR_DIR/binlog" )
  rm -f "$PITR_DIR"/binlog/mysql-bin.* "$PITR_DIR"/transactions.tsv # 이전에 가져온 작업 사본만 지움

  if [[ -n ${BACKUP:-} ]]; then
    log "지정한 백업: $BACKUP"; cp "$BACKUP" "$PITR_DIR/backup.sql.gz"
  else
    # 자동(auto/)·수동 백업 중 이름(시각)이 가장 늦은 것
    b=$(run gbchat-db-2 "sudo sh -c 'ls -1 $REMOTE/backup/auto/gbchat-*.sql.gz $REMOTE/backup/gbchat-*.sql.gz 2>/dev/null'" | awk -F/ '{ print $NF "\t" $0 }' | sort | tail -1 | cut -f2)
    [[ -n $b ]] || { echo "db-2 에 백업이 없음" >&2; exit 1; }
    log "최근 전체 백업: gbchat-db-2:$b"
    run gbchat-db-2 "sudo cat $b" > "$PITR_DIR/backup.sql.gz"
    [[ $(sha256sum "$PITR_DIR/backup.sql.gz" | cut -d' ' -f1) == "$(run gbchat-db-2 "sudo sha256sum $b" | cut -d' ' -f1)" ]] || { echo "  백업 체크섬이 다름" >&2; exit 1; }
    echo "  $(du -h "$PITR_DIR/backup.sql.gz" | cut -f1), 체크섬 일치"
  fi

  log "주 서버(${P[0]}) binlog"
  # 지금 쓰는 파일을 닫고, 그 뒤 새로 열린 마지막 파일(실수 이후의 쓰기만 있고 계속 커짐)은 받지 않음.
  # 닫힌 파일만 받으므로 크기가 SHOW BINARY LOGS 와 정확히 같아야 함
  echo 'FLUSH BINARY LOGS' | sql "${P[0]}" "${P[1]}"
  local logs=()
  mapfile -t logs < <(echo 'SHOW BINARY LOGS' | sql "${P[0]}" "${P[1]}")
  unset 'logs[-1]'
  for line in "${logs[@]}"; do
    IFS=$'\t' read -r f size _ <<<"$line"
    # ssh 가 표준입력을 먹지 않게 /dev/null 을 줌
    compose "${P[0]}" "${P[1]}" exec -T mysql cat "/var/lib/mysql/$f" < /dev/null > "$PITR_DIR/binlog/$f"
    want=$(stat -c %s "$PITR_DIR/binlog/$f")
    [[ $want == "$size" ]] || { echo "  $f 크기가 다름 ($want / $size)" >&2; exit 1; }
  done
  echo "  $(find "$PITR_DIR/binlog" -name 'mysql-bin.*' | wc -l)개, $(du -sh "$PITR_DIR/binlog" | cut -f1)"

  # binlog 가 백업 이후를 모두 갖고 있어야 함 (보관 3일이 지나 지워진 구간이 있으면 그 사이를 되살릴 수 없음)
  purged=$(bash config/pitr.sh backup-gtid "$PITR_DIR")
  [[ $(echo "SELECT GTID_SUBSET(@@gtid_purged, '$purged')" | sql "${P[0]}" "${P[1]}") == 1 ]] ||
    { echo "  주 서버 binlog 가 백업 시점 이후를 다 갖고 있지 않음 (더 최근 백업이 필요)" >&2; exit 1; }
  echo "  백업 이후 binlog 가 빠짐없이 있음"
  log "트랜잭션 목록"
  bash config/pitr.sh list "$PITR_DIR" "${PITR_TABLE:-}"
  echo "  ($(( $(date +%s) - t0 ))초) 다음: STOP_GTID=<실수한 GTID> RESTORE_TABLE=db.table RESTORE_WHERE='조건' config/deploy.sh pitr"
}
# 노트북 임시 MySQL 에서 STOP_GTID 직전 상태를 만들어 RESTORE_TABLE 의 RESTORE_WHERE 행을 파일로 뽑음
pitr() {
  local out now
  [[ -n ${STOP_GTID:-} && -n ${RESTORE_TABLE:-} && -n ${RESTORE_WHERE:-} ]] ||
    { echo "STOP_GTID, RESTORE_TABLE, RESTORE_WHERE 가 필요 (먼저 pitr-fetch 로 GTID 확인)" >&2; exit 1; }
  log "노트북 임시 MySQL 에서 $STOP_GTID 직전까지 복구"
  out=$(bash config/pitr.sh restore "$PITR_DIR" "$STOP_GTID" "$RESTORE_TABLE" "$RESTORE_WHERE")
  read_roles >/dev/null
  now=$(echo "SELECT COUNT(*) FROM \`${RESTORE_TABLE%%.*}\`.\`${RESTORE_TABLE#*.}\` WHERE $RESTORE_WHERE" | sql "${P[0]}" "${P[1]}")
  echo "  지금 주 서버의 같은 조건 행: ${now}개. 복구 파일은 INSERT IGNORE 라 없는 행만 들어감(있는 행은 그대로)"
  echo "  다음: CONFIRM=${P[0]} PITR_FILE='$out' config/deploy.sh pitr-apply"
}
pitr_apply() {
  [[ -s ${PITR_FILE:-} ]] || { echo "PITR_FILE 이 없음" >&2; exit 1; }
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
  [[ ${CONFIRM:-} == "${P[0]}" ]] || { echo "주 서버 ${P[0]} 에 $(basename "$PITR_FILE") 를 넣음 (INSERT IGNORE). 맞으면 CONFIRM=${P[0]} 로 다시 실행" >&2; exit 1; }
  log "${P[0]} 에 복구 행 넣기"
  sql "${P[0]}" "${P[1]}" < "$PITR_FILE"
  echo "  완료. 복제로 다른 서버에도 들어감"
  if [[ -n ${RESTORE_TABLE:-} && -n ${RESTORE_WHERE:-} ]]; then
    echo "  지금 주 서버의 같은 조건 행: $(echo "SELECT COUNT(*) FROM \`${RESTORE_TABLE%%.*}\`.\`${RESTORE_TABLE#*.}\` WHERE $RESTORE_WHERE" | sql "${P[0]}" "${P[1]}")개"
  fi
}

# ---------- 전체 복원 (클러스터를 새로 만든 뒤 백업 넣기: 재해 복구, 전체 재생성) ----------
# 순서: uploads-backup·backup (지우기 전) → terraform destroy/apply → deploy.sh db, sentinel → restore-full → deploy.sh app
# 전체 덤프(--all-databases, GTID 포함)에서 앱 DB 만 꺼내 넣는다. 사용자·복제 계정(mysql DB)은 deploy.sh db 가 .env.prod 로 이미 만들었다.
# 덤프의 SQL_LOG_BIN=0·GTID_PURGED 를 빼서 일반 트랜잭션으로 넣는다 → binlog 에 남아 복제 서버에도 그대로 들어감
db_only_sql() { # db — 표준입력의 전체 덤프에서 그 DB 부분과 앞뒤 세션 설정만
  awk -v db="$1" '
    gtid { if (/;[[:space:]]*$/) gtid = 0; next }
    /^SET @@GLOBAL.GTID_PURGED/ { if (!/;[[:space:]]*$/) gtid = 1; next }
    /^SET @MYSQLDUMP_TEMP_LOG_BIN/ { next }
    /^SET @@SESSION.SQL_LOG_BIN/ { if (seen) keep = 1; next }  # 마지막 것(복원)은 꼬리 시작 표시
    /^-- Current Database: / { seen = 1; keep = ($0 == "-- Current Database: `" db "`") }
    !seen || keep { print }'
}
db_checksums() { # host role — 앱 DB 테이블별 행 수·체크섬 (복원 전후 비교용)
  echo "SELECT table_name FROM information_schema.tables WHERE table_schema='groupbuy' ORDER BY table_name" | sql "$1" "$2" |
    while read -r t; do echo "$t $(echo "SELECT COUNT(*) FROM groupbuy.\`$t\`" | sql "$1" "$2") $(echo "CHECKSUM TABLE groupbuy.\`$t\`" | sql "$1" "$2" | awk '{print $2}')"; done
}
db_checksum() { # 지금 주 서버의 값을 파일로 (전체 재생성 전에 남겨 두고 restore-full 의 EXPECT 로 비교)
  read_roles >&2
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
  db_checksums "${P[0]}" "${P[1]}"
}
uploads_backup() { # 업로드 이미지를 노트북으로. 공유(NFS) 구성이면 db-2 한 곳, 옛 구성(서버마다 따로)이면 앱 서버별로
  local n f ts
  ts=$(date +%Y%m%d-%H%M%S)
  ( umask 077; mkdir -p "$BACKUP_LOCAL" )
  if run gbchat-app-1 "findmnt -n -t nfs4 $REMOTE/data/uploads >/dev/null"; then
    f="$BACKUP_LOCAL/uploads-$ts-shared.tar.gz"
    run gbchat-db-2 "sudo tar -C $SHARED_UPLOADS -czf - ." | ( umask 077; cat > "$f" )
    echo "  공유 디렉터리: $(tar -tzf "$f" | grep -cv '/$')개 파일 → $f"
    return
  fi
  for n in 1 2; do
    f="$BACKUP_LOCAL/uploads-$ts-app-$n.tar.gz"
    run gbchat-app-$n "sudo tar -C $REMOTE/data/uploads -czf - ." | ( umask 077; cat > "$f" )
    echo "  app-$n: $(tar -tzf "$f" | grep -cv '/$')개 파일 → $f"
  done
}
restore_full() {
  local t0 f n cnt
  t0=$(date +%s)
  [[ -s ${BACKUP_FILE:-} ]] || { echo "BACKUP_FILE(로컬 .sql.gz)이 없음" >&2; exit 1; }
  if [[ -s $BACKUP_FILE.sha256 ]]; then
    [[ $(sha256sum "$BACKUP_FILE" | cut -d' ' -f1) == $(cut -d' ' -f1 "$BACKUP_FILE.sha256") ]] || { echo "백업 체크섬이 다름" >&2; exit 1; }
  fi
  log "MySQL 상태"
  read_roles
  [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음 (deploy.sh db 먼저)" >&2; exit 1; }
  # 새로 만든 클러스터에만: 앱 테이블이 하나라도 있으면 멈춤 (운영 데이터를 덮어쓰지 않게)
  cnt=$(echo "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='groupbuy'" | sql "${P[0]}" "${P[1]}")
  [[ $cnt == 0 ]] || { echo "${P[0]} 의 groupbuy 에 테이블이 ${cnt}개 있음. restore-full 은 새로 만든 클러스터에만 쓴다 (앱 배포 전)" >&2; exit 1; }
  [[ ${CONFIRM:-} == "${P[0]}" ]] || { echo "주 서버 ${P[0]} 에 $(basename "$BACKUP_FILE") 의 groupbuy 를 넣음. 맞으면 CONFIRM=${P[0]} 로 다시 실행" >&2; exit 1; }
  log "${P[0]} 에 앱 DB 넣기"
  gzip -dc "$BACKUP_FILE" | db_only_sql groupbuy | sql "${P[0]}" "${P[1]}"
  echo "  $(( $(date +%s) - t0 ))초"
  if [[ ${#R[@]} -gt 0 ]]; then
    log "복제 서버 ${R[0]} 따라오기 확인"
    for n in $(seq 1 60); do
      [[ $(db_checksums "${P[0]}" "${P[1]}") == "$(db_checksums "${R[0]}" "${R[1]}")" ]] && { echo "  주·복제 체크섬 일치"; break; }
      [[ $n == 60 ]] && { echo "  복제 서버가 따라오지 않음 (복제 상태 확인)" >&2; exit 1; }
      sleep 2
    done
  fi
  if [[ -s ${EXPECT:-} ]]; then
    if diff <(db_checksums "${P[0]}" "${P[1]}") "$EXPECT"; then echo "  재생성 전 값(EXPECT)과 테이블별 행 수·체크섬 일치"
    else echo "  재생성 전 값과 다름 (위 diff)" >&2; exit 1; fi
  else
    db_checksums "${P[0]}" "${P[1]}" | sed 's/^/  /'
  fi
  # 업로드 파일: 백업 묶음(옛 구성의 서버별 묶음 여러 개도 가능)을 모두 db-2 공유 디렉터리 한 곳에 푼다. 파일 이름이 UUID 라 겹치지 않음
  for f in ${UPLOADS:-}; do
    [[ -s $f ]] || { echo "UPLOADS 파일 없음: $f" >&2; exit 1; }
    run gbchat-db-2 "sudo test -d $SHARED_UPLOADS && sudo tar -C $SHARED_UPLOADS -xzf - && sudo chown -R 999:999 $SHARED_UPLOADS" < "$f"
    echo "  $(basename "$f"): $(tar -tzf "$f" | grep -cv '/$')개 → db-2 공유 디렉터리"
  done
  [[ -z ${UPLOADS:-} ]] || echo "  공유 디렉터리 파일 $(run gbchat-db-2 "sudo find $SHARED_UPLOADS -type f | wc -l")개"
  echo "  전체 $(( $(date +%s) - t0 ))초. 다음: config/deploy.sh app"
}

# ---------- 보안 (시나리오 S4) ----------
# 앱 서버 외부 통신 감시 (config/security). push_config 뒤에 호출
install_egress_monitor() { # host
  run "$1" "set -e; cd $REMOTE/config/security
    sudo install -m 644 gbchat-egress.service gbchat-egress-metrics.service gbchat-egress-metrics.timer /etc/systemd/system/
    sudo systemctl daemon-reload
    sudo systemctl enable gbchat-egress.service gbchat-egress-metrics.timer >/dev/null 2>&1
    sudo systemctl restart gbchat-egress.service && sudo systemctl start gbchat-egress-metrics.timer
    sudo bash quiet-os.sh | sed 's/^/  /'
    echo \"  외부 통신 감시: \$(systemctl is-active gbchat-egress.service), 지표 \$(systemctl is-active gbchat-egress-metrics.timer)\""
}
egress_monitor() {
  local n
  for n in 1 2; do
    log "gbchat-app-$n: 외부 통신 감시 설치"
    push_config "gbchat-app-$n"
    install_egress_monitor "gbchat-app-$n"
  done
}
# .env.prod 의 값 하나를 바꿈 (값은 환경변수로만 넘김 → 명령줄·출력에 남지 않음)
set_secret() ( # key value
  umask 077
  K=$1 V=$2 awk 'BEGIN { FS = OFS = "=" } $1 == ENVIRON["K"] { print ENVIRON["K"] "=" ENVIRON["V"]; next } { print }' "$ENV_FILE" > "$ENV_FILE.tmp"
  mv "$ENV_FILE.tmp" "$ENV_FILE"
)
# 유출이 의심되는 시크릿 교체. DB_PASSWORD 는 MySQL 이중 비밀번호로 무중단:
#   새 비밀번호 추가(옛 것도 유효) → 앱을 한 대씩 새 값으로 재시작 → 옛 비밀번호 폐기
# JWT_SECRET 은 바꾸는 순간 기존 로그인이 모두 무효가 됨 (유출된 토큰을 끊는 것이 목적)
rotate_secret() { # key
  local key=${1:-} new t0 bak user
  case $key in
    DB_PASSWORD) new=$(rand 32) ;;
    JWT_SECRET) new=$(rand 64) ;;
    *) echo "지원: DB_PASSWORD, JWT_SECRET" >&2; exit 1 ;;
  esac
  [[ ${CONFIRM:-} == "$key" ]] || { echo "$key 를 새 무작위 값으로 바꾸고 앱을 한 대씩 다시 배포함. 맞으면 CONFIRM=$key 로 다시 실행" >&2; exit 1; }
  t0=$(date +%s)
  bak="$ENV_FILE.bak-$(date +%Y%m%d-%H%M%S)"
  ( umask 077; cp "$ENV_FILE" "$bak" )
  if [[ $key == DB_PASSWORD ]]; then
    log "MySQL 상태"
    read_roles
    [[ ${#P[@]} -gt 0 ]] || { echo "주 서버가 없음" >&2; exit 1; }
    user=$(secret DB_USERNAME)
    # 지난 교체가 중간에 멈춰 보조 비밀번호가 남아 있으면 멈춤. 그대로 다시 하면 RETAIN 이 보조 비밀번호(아직 일부 앱이 쓰는
    # 원래 값)를 지난번 새 값으로 바꿔, 아직 새 값을 받지 못한 앱 서버가 DB 접속을 잃는다
    if [[ $(printf "SELECT JSON_CONTAINS_PATH(IFNULL(user_attributes,'{}'),'one','\$.additional_password') FROM mysql.user WHERE user='%s' AND host='%%';\n" "$user" | sql "${P[0]}" "${P[1]}") != 0 ]]; then
      echo "MySQL 계정 '$user' 에 보조 비밀번호가 남아 있음 = 지난 교체가 끝나지 않음. 다시 교체하지 않고 멈춤." >&2
      echo "  .env.prod 의 DB_PASSWORD 가 새 값이면: config/deploy.sh app 으로 앱을 마저 배포한 뒤 'ALTER USER ... DISCARD OLD PASSWORD'" >&2
      echo "  (docs/RUNBOOK-mysql-failover.md 5절)" >&2
      exit 1
    fi
    log "MySQL: 새 비밀번호 추가 (옛 비밀번호도 당분간 유효)"
    printf "ALTER USER '%s'@'%%' IDENTIFIED BY '%s' RETAIN CURRENT PASSWORD;\n" "$user" "$new" | sql "${P[0]}" "${P[1]}"
  fi
  set_secret "$key" "$new"
  echo "  $ENV_FILE 의 $key 교체 (옛 파일: $bak — 교체가 끝나면 지움)"
  log "앱을 한 대씩 새 값으로 다시 배포"
  deploy_app
  if [[ $key == DB_PASSWORD ]]; then
    log "MySQL: 옛 비밀번호 폐기"
    printf "ALTER USER '%s'@'%%' DISCARD OLD PASSWORD;\n" "$user" | sql "${P[0]}" "${P[1]}"
    # db-1 의 .env 에도 DB_PASSWORD 가 있음(첫 초기화 때만 쓰임). 옛 값이 서버 파일에 남지 않게 갱신 (컨테이너 재시작 없음)
    EXTRA_ENV=()
    push_env gbchat-db-1 db-1 MYSQL_ROOT_PASSWORD DB_USERNAME DB_PASSWORD REPL_PASSWORD EXPORTER_PASSWORD REDIS_PASSWORD
  fi
  echo "  $key 교체 완료: $(( $(date +%s) - t0 ))초"
}

# ---------- 상태 ----------
status() {
  for h in gbchat-db-1 gbchat-db-2 gbchat-app-1 gbchat-app-2; do
    log "$h"
    run "$h" "docker ps --format '  {{.Names}}\t{{.Status}}'"
  done
  log "MySQL 역할과 복제"
  read_roles
  # 조회가 실패해도 Redis 상태까지는 보여 줌 (set -e 로 여기서 멈추지 않게)
  if [[ ${#R[@]} -gt 0 ]]; then
    echo 'SHOW REPLICA STATUS\G' | sql "${R[0]}" "${R[1]}" -s | grep -E 'Source_Host:|Replica_(IO|SQL)_Running:|Seconds_Behind_Source|Last_(IO_)?Error:' || true
  else
    echo "  주의: MySQL 복제 서버가 없음 (주 서버 장애 시 승격할 곳이 없음)"
  fi
  if [[ ${O[3]:-} == detached ]]; then
    echo "  ${O[0]}: 복제에서 떨어진 읽기 전용 서버. 주 서버 백업으로 다시 만들 때까지 'deploy.sh db' 를 쓰지 않음"
  fi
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
  db-promote) db_promote ;;
  db-rejoin) db_rejoin ;;
  db-switchover) db_switchover ;;
  backup) backup ;;
  db-rebuild) db_rebuild ;;
  pitr-fetch) pitr_fetch ;;
  pitr) pitr ;;
  pitr-apply) pitr_apply ;;
  db-checksum) db_checksum ;;
  uploads-backup) uploads_backup ;;
  restore-full) restore_full ;;
  egress-monitor) egress_monitor ;;
  rotate-secret) rotate_secret "${2:-}" ;;
  *) sed -n '3,/^# ====/p' "$0"; exit 1 ;;
esac
