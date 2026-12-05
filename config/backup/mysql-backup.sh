#!/usr/bin/env bash
# MySQL 전체 백업. db-2 의 systemd 타이머(gbchat-backup.timer)가 매일 04:00 에 실행한다.
# 같은 서버의 MySQL(평소에는 복제 서버라 주 서버 부담 없음)을 덤프한다.
# 시점 복구(PITR)는 이 덤프 + 주 서버 binlog 로 한다 (config/pitr.sh, docs/RUNBOOK-mysql-failover.md).
#
#   bash mysql-backup.sh [역할 폴더, 기본 db-2]
#
# 성공 시각을 node-exporter textfile 지표로 남겨 Prometheus 가 BackupStale 알림을 낸다.
set -euo pipefail
ROLE=${1:-db-2}
DIR=/opt/gbchat/backup/auto
KEEP_DAYS=${KEEP_DAYS:-7}
PROM=/var/lib/prometheus/node-exporter/gbchat_backup.prom

install -d -m 700 "$DIR"
t0=$(date +%s)
name="gbchat-$(date +%Y%m%d-%H%M%S)-$ROLE.sql.gz"
tmp="$DIR/.$name.part"
trap 'rm -f "$tmp"' EXIT

cd "/opt/gbchat/config/$ROLE"
# --single-transaction: 쓰기를 막지 않는 일관된 스냅샷. --set-gtid-purged=ON: 이 덤프가 어느 트랜잭션까지 담았는지 기록
# (PITR 때 binlog 를 다시 적용하면 이미 담긴 트랜잭션은 GTID 로 자동으로 건너뜀)
docker compose exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqldump -uroot --all-databases --single-transaction --triggers --routines --events --set-gtid-purged=ON --flush-privileges' |
  gzip > "$tmp"
[[ $(gzip -dc "$tmp" | tail -1) == '-- Dump completed'* ]] || { echo "덤프가 끝까지 써지지 않음" >&2; exit 1; }
mv "$tmp" "$DIR/$name"
(cd "$DIR" && sha256sum "$name" > "$name.sha256")

# 보관 기간이 지난 자동 백업만 지움 (수동 백업 /opt/gbchat/backup/*.sql.gz 는 건드리지 않음)
find "$DIR" -maxdepth 1 -name 'gbchat-*.sql.gz*' -mtime +"$KEEP_DAYS" -delete

size=$(stat -c %s "$DIR/$name")
dur=$(( $(date +%s) - t0 ))
cat > "$PROM.tmp" <<EOF
# HELP gbchat_backup_last_success_timestamp_seconds Last successful MySQL full backup (unix time)
# TYPE gbchat_backup_last_success_timestamp_seconds gauge
gbchat_backup_last_success_timestamp_seconds $(date +%s)
# HELP gbchat_backup_size_bytes Size of the last MySQL full backup
# TYPE gbchat_backup_size_bytes gauge
gbchat_backup_size_bytes $size
# HELP gbchat_backup_duration_seconds Duration of the last MySQL full backup
# TYPE gbchat_backup_duration_seconds gauge
gbchat_backup_duration_seconds $dur
EOF
chmod 644 "$PROM.tmp"
mv "$PROM.tmp" "$PROM"
echo "백업 완료: $DIR/$name (${size} bytes, ${dur}초)"
