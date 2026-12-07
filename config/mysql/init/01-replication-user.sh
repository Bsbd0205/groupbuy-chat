#!/bin/bash
# db-1 첫 기동 때만 실행 (데이터 디렉터리가 비어 있을 때). db-2 가 쓰는 복제 계정 생성
set -euo pipefail
mysql -uroot -p"${MYSQL_ROOT_PASSWORD}" <<SQL
CREATE USER IF NOT EXISTS 'repl'@'10.10.2.%' IDENTIFIED BY '${REPL_PASSWORD}';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'10.10.2.%';
SQL
