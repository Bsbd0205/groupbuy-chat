# 캡처 목록

공인 IP 는 보이지 않는다(브라우저 주소창 없음, 터미널 출력에는 VPC 내부 10.10.x 만).

| 파일 | 내용 | 촬영 |
|---|---|---|
| `ci-actions.png` | GitHub Actions 실행 목록. 맨 위 ci #42 = 커밋 `070f98f`(단계별 결과 `static-analysis/final/07-ci-run-42.txt`) | 12-07 |
| `k6-after-20rps.png` | k6 20 RPS 결과 (개선 후) | 12-07 |
| `conftest.png` | conftest verify 16/16, 최종 plan 15/15 | 12-07 |
| `ui-2-new.png` ~ `ui-7-mobile.png` | 재생성 뒤 운영(LB)에서 `tests/ui-e2e.mjs` 로 찍은 화면: 글 작성, 목록, 상세(참여 후), 두 사용자 채팅(주최·참여, XSS 문자열이 글자로 표시), 모바일 | 12-07 17:04 |
| `recreate-terraform.png` | 전체 재생성의 destroy plan → destroy(129초) → conftest 15/15 → apply(151초) → 재생성 뒤 plan No changes. 실제 출력에서 resource 줄만 남김 | 12-07 |
| `recreate-restore-verify.png` | `restore-full` 출력(EXPECT 와 테이블별 일치, 업로드 6개), 이미지 6개 × LB 8회 모두 200, 새 이미지 8회 200, 관리 경로 404 | 12-07 |
| `prometheus-targets.png` | 재생성 뒤 Prometheus 대상 11개 모두 UP, 앱은 관리 포트 **8081** | 12-07 17:0x |
| `prometheus-alerts.png` | 알림 규칙 8개 그룹 전체, Watchdog 만 firing(정상) | 12-07 17:0x |


## 사용자 계정 화면 (사용자가 촬영, 12-07 17:11~17:20)

| 파일 | 내용 |
|---|---|
| `discord-s1-no-replica.png` | S1: `MySQLNoReplica` 발생(12-06 15:10:11) → 복구(15:11:11). Discord 도착 오후 3:10 |
| `discord-s4-egress.png` | S4: `UnexpectedEgress` 12-05 15:07:04 발생(차단 확인용 연결이 먼저 울린 무효 측정, 시나리오 문서 참고)과 15:10:34~15:12:49 모의 침해 알림의 복구 |
| `discord-s4-monitor-broken.png` | S4: `EgressMonitorBroken` 재시험 12-06 14:54:49 발생 → 14:55:49 복구 |
| `discord-recreate-1~3.png` | 12-07 전체 재생성: 16:10 **알림 경로 끊김**(healthchecks.io), 16:28 `AppDown`, **알림 경로 복구**, `UploadsNotShared`·`EgressMonitorBroken`(배포 순서상 예상된 것), `UnexpectedEgress`(motd-news, 재생성 기록 문제 3), `RecreateTest`, 그리고 모두 복구됨 |
| `healthchecks-down-up.png` | healthchecks.io 이벤트: 16:10 up→down, 16:29 down→up (Alertmanager 생존 신호 재개). 출발지 공인 IP 는 가림 |

웹훅 URL·ping URL 은 어느 캡처에도 없음을 확인했다.
