# 런북: MySQL 주 서버 전환

MySQL 은 db-1(주) → db-2(복제), GTID 비동기 복제다. 자동 전환은 두지 않는다(요구사항: RTO 15분, 수동). 서버가 2대뿐이라 자동 전환은 네트워크만 끊긴 경우에 두 곳이 동시에 쓰기를 받는 위험(split-brain)이 크다.

모든 명령은 레포 루트에서 VPN 을 연결한 채 실행한다. 지금 역할은 `config/deploy.sh status` 의 "MySQL 역할과 복제" 에서 본다.

## 1. 주 서버 장애 (계획 없는 전환)

알림: Discord `MySQLDown`(30초 지속 시) → 확인 → 승격.

1. **멈췄는지 확인.** `config/deploy.sh status` 에서 주 서버가 `down`(서버는 닿는데 MySQL 이 안 뜸)인지 본다.
   - `unreachable`(서버 자체에 닿지 않음)이면 MySQL 이 정말 멈췄는지 알 수 없다. 네트워크만 끊긴 것일 수 있다. CloudStack 콘솔에서 VM 이 멈췄거나 MySQL 이 죽은 것을 확인한 뒤에만 `FORCE=1` 로 진행한다.
2. **승격:** `config/deploy.sh db-promote`. 스크립트가 하는 일:
   1. 복제 서버가 이미 받아 둔 로그를 모두 적용할 때까지 기다린다(IO 스레드만 먼저 멈춤).
   2. 복제를 끊고 읽기 전용을 해제한다.
   3. 앱 두 대의 `DB_HOST` 를 새 주 서버로 바꿔 다시 만들고, ready 를 확인한다.
   - 걸린 시간을 출력한다.
   - 주 서버가 살아 있으면(`primary`) 승격하지 않고 멈춘다.
3. **확인:** 화면에서 글 작성·채팅이 되는지 본다. `config/deploy.sh status` 에서 새 주 서버가 `primary` 인지 확인한다.

이 상태에서는 복제 서버가 없다(알림 `MySQLDown` 이 옛 주 서버 기준으로 계속 울림). 아래 2절로 빨리 복구한다.

## 2. 옛 주 서버 되살리기

`config/deploy.sh db-rejoin`:

1. 앱이 새 주 서버를 보고 있는지 확인한다. 아니면 멈춘다.
2. 옛 주 서버의 MySQL 을 켜고 **바로 읽기 전용**으로 만든다.
3. **옛 주 서버에만 있는 트랜잭션**(GTID)을 센다. 비동기 복제라 장애 직전에 커밋됐지만 복제되지 못한 쓰기다. 이것이 전환 때 잃은 데이터(RPO)다.
   - 0개면 새 주 서버의 복제로 붙인다.
   - 1개 이상이면 그대로 붙일 수 없어 멈춘다(읽기 전용 상태 유지). 잃은 쓰기를 기록하고, 새 주 서버의 백업으로 옛 서버를 다시 만든다(백업·복구 절차 참고).
   - 이 서버는 `status` 에 `detached`(읽기 전용인데 복제 설정 없음)로 나온다. 그동안의 쓰기를 따라오지 않았으므로 `db-promote` 는 이 서버를 승격하지 않고, `deploy.sh db` 도 실행을 거부한다(그대로 복제를 붙이면 두 서버 데이터가 조용히 어긋난다).
   - 다시 만들기 전에 잃은 쓰기의 실제 값이 남은 binlog 파일을 서버 밖으로 복사해 둔다. 다시 만들면 사라진다. 값은 `mysqlbinlog -v --base64-output=DECODE-ROWS --include-gtids=<GTID>` 로 읽는다(MySQL 공식 이미지에 없어서 로컬에서 `percona/percona-server:8.4` 이미지로 실행).
4. **다시 만들기:** `CONFIRM=<서버> config/deploy.sh db-rebuild`.
   - 하는 일: 주 서버 전체 덤프(`backup`) → 대상 MySQL 멈춤 → 옛 데이터 폴더를 `mysql.old-<시각>` 으로 이름만 바꿈(지우지 않음) → 빈 폴더로 새로 초기화 → GTID 비우고 덤프 불러오기 → 복제 연결·읽기 전용 → 주 서버를 따라잡았는지, 새 서버에만 있는 트랜잭션이 없는지 확인.
   - 대상은 `detached`·`down` 서버만이다. 서버 이름을 `CONFIRM` 으로 적어야 실행한다. 앱은 주 서버만 보므로 서비스 영향은 없다.
   - 실패하면 출력된 "되돌리기" 명령으로 옛 폴더를 제자리에 돌린다. 옛 폴더는 확인이 끝난 뒤 따로 지운다.
   - 2026-12-05 실측: 64초(덤프·전송 13초, 초기화 27초, 불러오기 8초, 복제 연결·확인 10초). DB 0.4MB 기준.

## 3. 원래 구성으로 되돌리기 (계획된 교체)

`config/deploy.sh db-switchover`: 주·복제가 모두 정상일 때 역할을 바꾼다. 손실이 없다.

1. 주 서버를 읽기 전용으로 바꿔 쓰기를 막는다.
2. 복제 서버가 끝까지 따라잡을 때까지 기다린다(30초 안에 못 따라잡으면 취소하고 쓰기를 다시 허용).
3. 역할을 바꾸고 앱을 새 주 서버로 돌린다.

쓰기가 막혀 있던 시간을 출력한다(앱 재시작 포함).

`config/deploy.sh db` 는 db-1 이 주 서버라고 가정한다. 그래서 db-2 가 주 서버이면 실행을 거부한다. 장애 처리 뒤에는 이 교체로 db-1 을 주 서버로 되돌려 둔다.

## 4. 실수로 지운 데이터 되살리기 (시점 복구)

복제는 삭제도 따라 하므로 전환으로는 못 되살린다. 매일 04:00 전체 백업(db-2)과 binlog(두 서버, 3일)로 실수 **직전** 상태를 노트북 Docker 에서 만들고, 필요한 행만 주 서버에 다시 넣는다. 서비스는 멈추지 않는다.

1. **어디까지 되살릴지 찾기:** `PITR_TABLE=groupbuy.chat_message config/deploy.sh pitr-fetch`
   - 최근 백업과 주 서버 binlog 를 `~/Documents/groupbuy-chat-backups/pitr/` 로 가져온다.
   - binlog 가 백업 이후를 빠짐없이 갖고 있는지 확인한다.
   - 그 테이블에서 삭제·수정이 있었던 최근 트랜잭션을 시각·행 수·GTID 와 함께 보여 준다. 사용자 신고 시각과 행 수로 실수한 트랜잭션을 고른다.
2. **복구:** `STOP_GTID=<그 GTID> RESTORE_TABLE=groupbuy.chat_message RESTORE_WHERE='chat_room_id = 123' config/deploy.sh pitr`
   - 노트북에 임시 MySQL 을 띄워 백업을 넣고, binlog 를 그 GTID 직전까지 다시 적용한다. 조건에 맞는 행을 `INSERT IGNORE` 파일로 뽑는다.
   - 임시 MySQL 은 끝나면 지운다. 실수한 GTID 가 적용된 상태가 되면 결과를 내지 않고 멈춘다.
3. **넣기:** 출력된 대로 `CONFIRM=<주 서버> PITR_FILE=… config/deploy.sh pitr-apply`. 없는 행만 들어가고 있는 행은 그대로다. 복제로 다른 서버에도 들어간다.

- 2026-12-05 실측(부하 중 채팅 246행 삭제): 약 7분(가져오기 108초, 복구 301초, 넣기 8초), 잃은 데이터 0 (`evidence/backup-pitr-2026-12-05.md`).
- 필요한 것: 노트북 Docker, VPN, 이미지 `mysql:8.4`·`percona/percona-server:8.4`(`mysqlbinlog`).
- 테이블 전체를 잘못 바꾼 경우(UPDATE 등)도 같은 방법으로 그 시점 행을 뽑을 수 있다. 다만 `INSERT IGNORE` 는 있는 행을 덮어쓰지 않는다. 바뀐 행을 되돌리려면 뽑은 파일을 보고 따로 판단한다.
- 백업이 26시간 넘게 없으면 `BackupStale` 알림이 울린다. 복구 전에 `ssh gbchat-db-2 'sudo ls /opt/gbchat/backup/auto'` 로 백업이 있는지 본다.

## 5. DB 비밀번호 교체가 중간에 멈췄을 때

`CONFIRM=DB_PASSWORD config/deploy.sh rotate-secret DB_PASSWORD` 는 ① MySQL 에 새 비밀번호 추가(`RETAIN CURRENT PASSWORD`, 옛 값도 유효) ② `.env.prod` 갱신 ③ 앱을 한 대씩 재배포 ④ 옛 비밀번호 폐기(`DISCARD OLD PASSWORD`) 순서다. ③ 에서 멈추면(예: app-2 준비 실패) 두 비밀번호가 모두 유효한 상태라 서비스는 계속된다.

1. **다시 `rotate-secret` 을 실행하지 않는다.** 보조 비밀번호가 남아 있으면 도구가 멈추도록 되어 있다. 그대로 한 번 더 바꾸면 보조 비밀번호가 지난번 새 값으로 바뀌어, 아직 원래 값을 쓰는 앱 서버가 DB 접속을 잃는다.
2. `.env.prod` 의 `DB_PASSWORD` 는 이미 새 값이다. 앱 배포 실패 원인을 고친 뒤 `config/deploy.sh app` 으로 두 대 모두 새 값으로 맞춘다.
3. 두 대 모두 ready 인지 확인한 뒤 주 서버에서 옛 비밀번호를 폐기한다: `ALTER USER '<DB_USERNAME>'@'%' DISCARD OLD PASSWORD;`

## 주의

- 앱은 배포 때 쓰기 가능한 MySQL 을 찾아 `DB_HOST` 로 넣는다. 쓰기 가능한 서버가 0개나 2개면 배포를 멈춘다.
- 옛 주 서버를 켤 때 처음 몇 초는 쓰기 가능 상태다(컨테이너 설정에 읽기 전용이 없음). 앱이 새 주 서버를 보고 있어서 이때 들어오는 쓰기는 없다. `db-rejoin` 이 켜자마자 읽기 전용으로 바꾼다. 옛 주 서버를 손으로 켜지 않는다.
- 복제는 삭제·잘못된 변경도 그대로 따라 한다. 실수로 지운 데이터는 전환이 아니라 백업으로 복구한다.
- 앱 관리 포트 8081 분리 전환 전후에도 `db-promote`·`db-rejoin`·`db-switchover` 는 그대로 써도 된다. 관리 포트는 서버 `.env` 로 정해져 장애 전환이 바꾸지 않고, 앱 준비 확인은 옛·새 이미지의 경로를 모두 받는다. 전환 전에 하면 안 되는 것(`app`·`all`·`rotate-secret`)과 전환 순서는 `docs/RUNBOOK-mgmt-port-switch.md`.
