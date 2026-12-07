# 런북: 전체 재생성과 백업 복원 (재해 복구 시험)

과제 요구 "destroy 후 apply 로 다시 만들 수 있어야 한다"를 **최종 코드**로 다시 확인하고, 백업에서 데이터를 되살리는 시간(RTO)을 잰다.
마지막 전체 재생성(`evidence/recreate-2026-12-03.md`)은 S4 송신 ACL·관리 포트 분리 이전이라 다시 한다.
실행 예정: 2026-12-07, S4 외부 통신 24시간 집계(15시쯤)를 마친 뒤. destroy·apply 는 plan 을 보여 주고 승인받은 뒤 한다.

재생성에 함께 넣는 변경:
- **업로드 이미지 공유(db-2 NFS)**: 앱 서버마다 따로 저장해 이미지가 두 번에 한 번 404 였던 문제(아래 "발견한 문제")를 고친다. ACL 규칙 13(web → data 2049), `deploy.sh` 의 `nfs_server`·`nfs_client`, 알림 `UploadsNotShared`.
- 관리 포트 8081 전환(`docs/RUNBOOK-mgmt-port-switch.md`)은 재생성 안에서 끝난다. 새 클러스터에는 처음부터
새 이미지·8081·ACL 규칙 33 만 올라가므로 phase 1·2 로 나눌 필요가 없다.

## 0. 미리 확인한 것 (2026-12-06)

| 항목 | 결과 |
|---|---|
| 백업에서 앱 DB 만 꺼내기 (`db_only_sql`) | 실제 백업(`gbchat-20261206-183502-db-2.sql.gz`)에서 꺼낸 SQL 을 노트북 MySQL 8.4(GTID 켬)에 넣음: 2초, **8개 테이블 행 수·체크섬이 운영과 일치**. GTID 가 1-6 → 1-47 로 늘어 binlog 에 기록됨(= 복제 서버에도 들어감) |
| 업로드 파일 백업 (`uploads-backup`) | 앱 서버별 3개씩 노트북으로 |
| 옛 데이터 폴더 | db-2 `mysql.old-20261205-122956` 은 노트북 복사(185개 파일 sha256 일치) 뒤 삭제 |
| NFS 공유 | 로컬 시험 실패: Docker Desktop 컨테이너 안에서는 커널 NFS 서버가 컨테이너 경로를 내보내지 못함(VM 과 조건이 다름). **재생성 때 실제 서버에서 처음 확인한다** (5단계 표) |
| 운영 DB 내용 | 회원 76명 모두 시험 계정(`load.test` 50, `ui.test` 14 등). 실제 사용자 데이터 없음 |

## 1. 지우기 전 (모두 읽기 전용)

```bash
# (1) S4 집계: 12-06 14:47 이후 UnexpectedEgress 횟수 → scenarios/S4 수치 확정 (Prometheus 기록이 사라지기 전)
config/deploy.sh backup                      # 새 전체 덤프 → 노트북 + db-2 (체크섬 확인)
config/deploy.sh db-checksum > ~/Documents/groupbuy-chat-backups/expect-<시각>.txt
config/deploy.sh uploads-backup              # 앱 서버별 업로드 파일
```
- 백업 뒤에는 쓰기를 하지 않는다(시험 트래픽 없음). 백업 이후 쓰기가 있으면 EXPECT 비교가 달라진다.
- 새 클러스터의 Alertmanager 는 db 배포 때 바로 뜨므로, 앱 배포 전까지 `AppDown`·`UploadsNotShared`·`EgressMonitorBroken` 이 Discord 로 간다(2026-12-07). `deploy.sh db` 직후 이 셋에 2시간 silence 를 걸고, 확인이 끝나면 해제한다. `UnexpectedEgress` 는 걸지 않는다(진짜 문제를 잡은 알림).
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
BACKUP_FILE=<1단계 백업> EXPECT=<1단계 체크섬> UPLOADS="<…app-1.tar.gz> <…app-2.tar.gz>" \
  CONFIRM=gbchat-db-1 config/deploy.sh restore-full
config/deploy.sh app         # 새 이미지 + 관리 포트 8081 + 외부 통신 감시
config/deploy.sh status
```
- `restore-full` 은 주 서버에 앱 테이블이 하나라도 있으면 멈춘다(운영 데이터 덮어쓰기 방지). 그래서 **app 배포 전에** 한다(앱이 뜨면 JPA 가 빈 테이블을 만든다).
- 앱 DB 만 넣는다. 덤프의 `mysql` DB(사용자·권한)는 넣지 않는다. 계정은 `deploy.sh db` 가 `.env.prod` 로 만든다.
- 넣은 뒤 주·복제 체크섬이 같아질 때까지 기다리고, EXPECT 와 테이블별로 비교한다.
- 업로드 파일은 옛 구성의 서버별 묶음 두 개를 db-2 공유 디렉터리 한 곳에 푼다(3 + 3 = 6개, 이름이 UUID 라 겹치지 않음).
- `deploy.sh db` 가 db-2 에 NFS 서버를, `deploy.sh app` 이 앱 서버에 마운트(`/etc/fstab`, soft, docker 보다 먼저)를 설정한다. 마운트가 안 되면 app 배포가 멈춘다.

## 5. 확인

| 확인 | 기대 |
|---|---|
| LB: `/`, `/livez`, `/readyz`, 목록 API | 200 |
| LB: `/actuator/prometheus`, `/swagger-ui/index.html`, `/v3/api-docs` | 404 |
| Prometheus targets | app(8081)·node·mysqld·redis 모두 up, 울리는 알림 없음(Watchdog 제외) |
| MySQL 복제·Redis 복제·Sentinel | IO/SQL Yes, 지연 0, Sentinel 3개 |
| 데이터 | EXPECT 와 일치, 로그인·채팅 기록 |
| 업로드 공유 | 두 앱 서버 `findmnt /opt/gbchat/data/uploads` 가 nfs4. **DB 의 이미지 6개를 LB 로 각 8번 요청해 모두 200** (전: 두 번에 한 번 404). 새 이미지를 올린 뒤 다시 8번 모두 200. 공유 디렉터리 파일 소유자 999 |
| NFS 알림 | node-exporter 에 `node_filesystem_size_bytes{mountpoint="/opt/gbchat/data/uploads",fstype="nfs4"}` 가 두 앱 서버 모두 있음, `UploadsNotShared` 없음 |
| 외부 통신 | 앱 서버 외부 443 차단, 감시 설치, `EgressMonitorBroken` 없음 |
| 알림 경로 | healthchecks.io 생존 신호 재개, 테스트 알림 Discord 도착(사용자 확인) |

## 6. 기록

`evidence/recreate-2026-12-07.md`: 단계별 시간, **RTO = destroy 시작부터 데이터 복원·서비스 정상까지**, 데이터 손실(백업 이후 쓰기 없음이면 0), 문제와 조치.
마지막에 `app_ready` 의 옛 이미지용 경로 삭제, 문서의 "전환 전" 문구 정리(관리 포트 런북 7·8단계).

## 발견한 문제: 업로드 이미지가 앱 서버마다 따로 저장됨 (2026-12-06)

- **언제부터:** 12-03 VM 4대 배포(`c7db7b9`)부터. `StorageService` 는 팀 코드 이관(12-01) 때부터 로컬 디렉터리에 저장하고, 주석에 "다중 인스턴스에서는 공유 스토리지를 마운트해야 함"이 있었는데 배포 설계에서 빠뜨렸다.
- **영향 (실측):** 운영 이미지 6개(app-1 에 3개, app-2 에 3개)를 LB 로 8번씩 요청하면 모두 `200 404 200 404 …`. 화면에서는 사진이 새로고침마다 보였다 안 보였다 한다. 운영 데이터는 시험 계정뿐이라 실제 피해는 없다.
- **고치는 방법 (사용자 결정, A안):** db-2 에 NFS 공유 디렉터리. 할당량 안에서 VM 추가 없음, 앱 코드 변경 없음.
- **남는 위험:** db-2 가 죽으면 이미지 업로드·조회만 실패한다(soft 마운트라 앱 요청이 멈춰 쌓이지 않음, 글·채팅은 정상). 이미지 백업은 db-2 와 노트북 사본뿐이다.
