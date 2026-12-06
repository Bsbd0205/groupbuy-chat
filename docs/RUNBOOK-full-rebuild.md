# 런북: 전체 재생성과 백업 복원 (재해 복구 시험)

과제 요구 "destroy 후 apply 로 다시 만들 수 있어야 한다"를 **최종 코드**로 다시 확인하고, 백업에서 데이터를 되살리는 시간(RTO)을 잰다.
마지막 전체 재생성(`evidence/recreate-2026-12-03.md`)은 S4 송신 ACL·관리 포트 분리 이전이라 다시 한다.
실행 예정: 2026-12-07, S4 외부 통신 24시간 집계(15시쯤)를 마친 뒤. destroy·apply 는 plan 을 보여 주고 승인받은 뒤 한다.

관리 포트 8081 전환(`docs/RUNBOOK-mgmt-port-switch.md`)은 재생성 안에서 끝난다. 새 클러스터에는 처음부터
새 이미지·8081·ACL 규칙 33 만 올라가므로 phase 1·2 로 나눌 필요가 없다.

## 0. 미리 확인한 것 (2026-12-06)

| 항목 | 결과 |
|---|---|
| 백업에서 앱 DB 만 꺼내기 (`db_only_sql`) | 실제 백업(`gbchat-20261206-183502-db-2.sql.gz`)에서 꺼낸 SQL 을 노트북 MySQL 8.4(GTID 켬)에 넣음: 2초, **8개 테이블 행 수·체크섬이 운영과 일치**. GTID 가 1-6 → 1-47 로 늘어 binlog 에 기록됨(= 복제 서버에도 들어감) |
| 업로드 파일 백업 (`uploads-backup`) | 앱 서버별 3개씩 노트북으로 |
| 옛 데이터 폴더 | db-2 `mysql.old-20261205-122956` 은 노트북 복사(185개 파일 sha256 일치) 뒤 삭제 |
| 운영 DB 내용 | 회원 76명 모두 시험 계정(`load.test` 50, `ui.test` 14 등). 실제 사용자 데이터 없음 |

## 1. 지우기 전 (모두 읽기 전용)

```bash
# (1) S4 집계: 12-06 14:47 이후 UnexpectedEgress 횟수 → scenarios/S4 수치 확정 (Prometheus 기록이 사라지기 전)
config/deploy.sh backup                      # 새 전체 덤프 → 노트북 + db-2 (체크섬 확인)
config/deploy.sh db-checksum > ~/Documents/groupbuy-chat-backups/expect-<시각>.txt
config/deploy.sh uploads-backup              # 앱 서버별 업로드 파일
```
- 백업 뒤에는 쓰기를 하지 않는다(시험 트래픽 없음). 백업 이후 쓰기가 있으면 EXPECT 비교가 달라진다.
- Grafana 에서 더 남길 화면이 있으면 여기서 찍는다. 재생성 뒤에는 지표 기록이 없다.

## 2. 최종 코드로 맞추기 (커밋)

- `config/monitoring/prometheus.yml` 앱 대상 `:8081`
- `terraform/network.tf` 규칙 30(8080, data 서브넷) 삭제 → `terraform plan` 이 "규칙 30 삭제" 만 보이는지 먼저 확인
- conftest 로 plan 검사 → `evidence/static-analysis/final/`

## 3. 지우고 다시 만들기 (각각 plan 승인 후)

| 단계 | 명령 | 2026-12-03 시간 |
|---|---|---|
| 지우기 | `terraform plan -destroy -out tfplan-destroy` → 확인 → `terraform apply tfplan-destroy` | 62초 |
| 만들기 | `terraform plan -out tfplan` → conftest → 확인 → `terraform apply tfplan` | 129초 |
| VM 준비 | cloud-init 완료 대기 (MTU 1450, docker, node-exporter) | 212초 |

공인 IP 두 개는 주소가 바뀔 수 있다. 배포 스크립트·ssh 설정은 `terraform output` 에서 읽는다. 옛 호스트 키는 known_hosts 에서 지운다.

## 4. 서비스와 데이터 되살리기

```bash
config/deploy.sh db          # MySQL 주·복제, Redis, 모니터링 (사용자·복제 계정은 .env.prod 로)
config/deploy.sh sentinel
BACKUP_FILE=<1단계 백업> EXPECT=<1단계 체크섬> UPLOADS_APP1=<…app-1.tar.gz> UPLOADS_APP2=<…app-2.tar.gz> \
  CONFIRM=gbchat-db-1 config/deploy.sh restore-full
config/deploy.sh app         # 새 이미지 + 관리 포트 8081 + 외부 통신 감시
config/deploy.sh status
```
- `restore-full` 은 주 서버에 앱 테이블이 하나라도 있으면 멈춘다(운영 데이터 덮어쓰기 방지). 그래서 **app 배포 전에** 한다(앱이 뜨면 JPA 가 빈 테이블을 만든다).
- 앱 DB 만 넣는다. 덤프의 `mysql` DB(사용자·권한)는 넣지 않는다. 계정은 `deploy.sh db` 가 `.env.prod` 로 만든다.
- 넣은 뒤 주·복제 체크섬이 같아질 때까지 기다리고, EXPECT 와 테이블별로 비교한다.

## 5. 확인

| 확인 | 기대 |
|---|---|
| LB: `/`, `/livez`, `/readyz`, 목록 API | 200 |
| LB: `/actuator/prometheus`, `/swagger-ui/index.html`, `/v3/api-docs` | 404 |
| Prometheus targets | app(8081)·node·mysqld·redis 모두 up, 울리는 알림 없음(Watchdog 제외) |
| MySQL 복제·Redis 복제·Sentinel | IO/SQL Yes, 지연 0, Sentinel 3개 |
| 데이터 | EXPECT 와 일치, 로그인·채팅 기록·이미지 조회 |
| 외부 통신 | 앱 서버 외부 443 차단, 감시 설치, `EgressMonitorBroken` 없음 |
| 알림 경로 | healthchecks.io 생존 신호 재개, 테스트 알림 Discord 도착(사용자 확인) |

## 6. 기록

`evidence/recreate-2026-12-07.md`: 단계별 시간, **RTO = destroy 시작부터 데이터 복원·서비스 정상까지**, 데이터 손실(백업 이후 쓰기 없음이면 0), 문제와 조치.
마지막에 `app_ready` 의 옛 이미지용 경로 삭제, 문서의 "전환 전" 문구 정리(관리 포트 런북 7·8단계).

## 알려진 문제 (재생성과 별개, 2026-12-06 발견)

업로드 이미지는 앱 서버마다 따로 저장된다(`StorageService` 가 로컬 디렉터리 사용, 공유 저장소 없음). 지금 app-1·app-2 에 서로 다른 파일이 3개씩 있다.
LB 가 이미지 요청을 다른 서버로 보내면 404 가 날 수 있다. 복원은 서버별로 제자리에 되돌려 지금 상태를 유지한다. 고치는 방법(공유 저장소 또는 DB·객체 저장소)은 리포트의 남은 위험에 적는다.
