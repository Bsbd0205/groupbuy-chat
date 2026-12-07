#!/usr/bin/env bash
# ============================================================
#  MySQL 시점 복구(PITR) — 노트북에서 실행 (Docker 필요). 운영 DB 는 건드리지 않는다.
#  보통은 deploy.sh pitr-fetch / pitr / pitr-apply 를 통해 쓴다 (docs/RUNBOOK-mysql-failover.md 4절).
#
#   config/pitr.sh list    <작업폴더> [db.table]
#        binlog 의 트랜잭션 목록을 <작업폴더>/transactions.tsv 로 만들고,
#        삭제·수정·DDL 이 있는 최근 트랜잭션 20개를 보여 줌 (실수한 트랜잭션의 GTID 찾기)
#   config/pitr.sh restore <작업폴더> <GTID> <db.table> <WHERE 조건>
#        로컬 임시 MySQL 에 백업을 넣고 binlog 를 <GTID> 직전까지 다시 적용한 뒤,
#        <db.table> 에서 <WHERE> 에 맞는 행을 INSERT IGNORE 문으로 뽑아 <작업폴더>/restore-*.sql 로 저장.
#        마지막 줄에 그 파일 경로를 출력. 임시 MySQL 은 끝나면 지움
#   config/pitr.sh backup-gtid <작업폴더>
#        백업에 담긴 트랜잭션(GTID 집합) 출력
#
#  <작업폴더>: backup.sql.gz (전체 덤프, --set-gtid-purged=ON) + binlog/ (주 서버 binlog 파일)
# ============================================================
set -euo pipefail
TOOL_IMAGE=${PITR_TOOL_IMAGE:-percona/percona-server:8.4} # mysqlbinlog (MySQL 공식 이미지에는 없음)
DB_IMAGE=${PITR_DB_IMAGE:-mysql:8.4}
CT=gbchat-pitr
export MSYS_NO_PATHCONV=1 # Git Bash 가 컨테이너 안 경로(/b)를 Windows 경로로 바꾸지 않게

die() { echo "$*" >&2; exit 1; }
hostpath() { (cd "$1" && { pwd -W 2>/dev/null || pwd; }); }
binlogs() { (cd "$1/binlog" && find . -maxdepth 1 -name 'mysql-bin.[0-9]*' -printf '%f\n' | sort); }
mysqlbinlog() { # 작업폴더 [mysqlbinlog 인자...] — 파일은 /b/<이름>
  local dir=$1; shift
  docker run --rm -e TZ=Asia/Seoul -v "$(hostpath "$dir/binlog"):/b:ro" --entrypoint mysqlbinlog "$TOOL_IMAGE" "$@"
}

# 트랜잭션 하나를 한 줄로: 파일, GTID 이벤트 위치, GTID, 시각, INSERT/UPDATE/DELETE 행 수, 테이블, 첫 SQL 문(DDL 등)
read -r -d '' AWK_TX <<'AWK' || true
function addt(t) { if (index(" " tbls " ", " " t " ") == 0) tbls = (tbls == "" ? t : tbls " " t) }
function flush() {
  if (gtid != "") printf "%s\t%s\t%s\t%s\t%d\t%d\t%d\t%s\t%s\n", f, gpos, gtid, ts, ins, upd, del, tbls, stmt
  gtid = ""; ins = upd = del = 0; tbls = ""; stmt = ""
}
/^# at [0-9]+$/ { pos = $3; next }
# 트랜잭션 경계는 GTID 이벤트 머리 줄이다 (GTID_NEXT 줄은 그 뒤에 나옴. 거기서 끊으면 위치가 한 칸씩 밀림)
/\tGTID\t/ {
  flush(); gpos = pos
  if (match($0, /^#[0-9]+ +[0-9]+:[0-9]+:[0-9]+/)) {
    s = substr($0, 2, RLENGTH - 1); split(s, a, / +/)
    ts = "20" substr(a[1], 1, 2) "-" substr(a[1], 3, 2) "-" substr(a[1], 5, 2) " " a[2]
  }
  next
}
/^SET @@SESSION.GTID_NEXT= '/ {
  g = $0; sub(/^SET @@SESSION.GTID_NEXT= '/, "", g); sub(/'.*/, "", g)
  if (g != "AUTOMATIC") gtid = g
  next
}
/^### INSERT INTO / { ins++; addt($4); next }
/^### UPDATE /      { upd++; addt($3); next }
/^### DELETE FROM / { del++; addt($4); next }
/^(TRUNCATE|DROP|ALTER|CREATE|RENAME|DELETE|UPDATE|INSERT|GRANT|REVOKE)/ { if (stmt == "") stmt = substr($0, 1, 80) }
END { flush() }
AWK

list() {
  local dir=$1 filter=${2:-} f
  [[ -d $dir/binlog ]] || die "$dir/binlog 이 없음"
  : > "$dir/transactions.tsv"
  for f in $(binlogs "$dir"); do
    mysqlbinlog "$dir" -v --base64-output=DECODE-ROWS "/b/$f" | awk -v f="$f" "$AWK_TX" >> "$dir/transactions.tsv"
  done
  echo "트랜잭션 $(wc -l < "$dir/transactions.tsv")개 → $dir/transactions.tsv" >&2
  [[ -n $filter ]] && filter="\`${filter%%.*}\`.\`${filter#*.}\`"
  echo "삭제·수정·DDL 이 있는 최근 트랜잭션 (시각 KST)${filter:+, 테이블 $filter}:"
  printf '%-19s  %-45s  %6s %6s %6s  %s\n' 시각 GTID INSERT UPDATE DELETE '테이블 / SQL'
  awk -F'\t' -v t="$filter" '($6 + $7 > 0 || $9 != "") && (t == "" || index($8, t) || index($9, t))' "$dir/transactions.tsv" |
    tail -20 | awk -F'\t' '{ printf "%-19s  %-45s  %6d %6d %6d  %s %s\n", $4, $3, $5, $6, $7, $8, $9 }'
}

backup_gtid() { # 덤프 머리의 SET @@GLOBAL.GTID_PURGED=/*!80000 '+'*/ '…'; (여러 줄일 수 있음)
  # awk 가 머리만 읽고 끝내면 gzip 이 SIGPIPE 로 실패함 → pipefail·set -e 로 조용히 종료되지 않게 gzip 실패는 무시
  { gzip -dc "$1/backup.sql.gz" || true; } | awk '/GTID_PURGED=/ { p = 1 } p { printf "%s", $0 } p && /;/ { exit }' |
    sed -E "s/.*\*\/ *'([^']*)'.*/\1/" | tr -d ' '
}

restore() {
  local dir=$1 gtid=$2 table=$3 where=$4
  local line file pos purged pw f t out n db tbl files=()
  [[ -s $dir/backup.sql.gz && -s $dir/transactions.tsv ]] || die "$dir 에 backup.sql.gz, transactions.tsv 가 필요 (list 먼저)"
  line=$(awk -F'\t' -v g="$gtid" '$3 == g' "$dir/transactions.tsv" | head -1)
  [[ -n $line ]] || die "binlog 에 $gtid 가 없음"
  IFS=$'\t' read -r file pos _ <<<"$line"
  purged=$(backup_gtid "$dir")
  [[ -n $purged ]] || die "백업에서 GTID 집합을 읽지 못함 (--set-gtid-purged=ON 덤프여야 함)"
  db=${table%%.*} tbl=${table#*.}

  # 임시 root 비밀번호는 환경변수로만 넘김 (docker 의 -e 이름 만 주면 현재 환경에서 값을 가져옴 → 명령줄에 안 남음)
  pw=$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-24)
  export MYSQL_ROOT_PASSWORD=$pw MYSQL_PWD=$pw
  docker rm -f "$CT" >/dev/null 2>&1 || true
  trap 'docker rm -f "$CT" >/dev/null 2>&1 || true' EXIT
  echo "임시 MySQL 시작 ($DB_IMAGE, 로컬 컨테이너 $CT, 포트 공개 안 함)" >&2
  docker run -d --name "$CT" -e MYSQL_ROOT_PASSWORD "$DB_IMAGE" --server-id=99 --gtid-mode=ON --enforce-gtid-consistency=ON \
    --skip-log-bin --performance-schema=OFF --character-set-server=utf8mb4 --collation-server=utf8mb4_unicode_ci >/dev/null
  q() { docker exec -i -e MYSQL_PWD "$CT" mysql -uroot -N -B "$@"; }
  for _ in $(seq 1 90); do q -h127.0.0.1 -e 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done
  q -h127.0.0.1 -e 'SELECT 1' >/dev/null || die "임시 MySQL 이 뜨지 않음"

  [[ $(q -e "SELECT GTID_SUBSET('$gtid', '$purged')") == 0 ]] || die "백업에 이미 $gtid 가 들어 있음. 그보다 오래된 백업이 필요"
  t=$(date +%s)
  q -e 'RESET BINARY LOGS AND GTIDS' # 새로 초기화한 서버에도 GTID 가 남아 있어 비워야 덤프의 GTID_PURGED 를 받음
  # 덤프에 운영 서버의 사용자 테이블이 들어 있어 root 비밀번호가 운영 값으로 바뀜.
  # 같은 연결이 끝나기 전에 임시 비밀번호로 되돌림 (운영 비밀번호를 이 도구에 넘기지 않기 위해)
  { gzip -dc "$dir/backup.sql.gz"; echo "ALTER USER 'root'@'localhost' IDENTIFIED BY '$pw'; FLUSH PRIVILEGES;"; } | q
  echo "백업 불러오기 $(( $(date +%s) - t ))초" >&2

  # 백업 이전 트랜잭션은 GTID 가 이미 있어 자동으로 건너뜀. --stop-position 은 마지막 파일에만 적용됨
  for f in $(binlogs "$dir"); do files+=("/b/$f"); [[ $f == "$file" ]] && break; done
  t=$(date +%s)
  mysqlbinlog "$dir" "${files[@]}" --stop-position="$pos" | q
  echo "binlog ${#files[@]}개를 $file 위치 $pos($gtid 직전)까지 적용 $(( $(date +%s) - t ))초" >&2
  [[ $(q -e "SELECT GTID_SUBSET('$gtid', @@gtid_executed)") == 0 ]] || die "임시 서버에 $gtid 가 적용됨 — 중단"

  n=$(q -e "SELECT COUNT(*) FROM \`$db\`.\`$tbl\` WHERE $where")
  out="$dir/restore-${gtid##*:}-$(date +%H%M%S).sql"
  { echo "USE \`$db\`;" # mysqldump 은 테이블 하나만 뽑으면 DB 선택문을 넣지 않음
    docker exec -e MYSQL_PWD "$CT" mysqldump -uroot --no-create-info --insert-ignore --skip-triggers --set-gtid-purged=OFF \
      --skip-add-locks --skip-disable-keys "$db" "$tbl" --where="$where"; } > "$out"
  echo "복구 시점의 $table ($where): ${n}행 → $out" >&2
  echo "$out"
}

case "${1:-}" in
  list) list "$2" "${3:-}" ;;
  restore) restore "$2" "$3" "$4" "$5" ;;
  backup-gtid) backup_gtid "$2" ;;
  *) sed -n '3,/^# ====/p' "$0"; exit 1 ;;
esac
