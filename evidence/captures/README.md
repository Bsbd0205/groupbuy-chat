# 캡처 목록

공인 IP 는 보이지 않는다(브라우저 주소창 없음, 터미널 출력에는 VPC 내부 10.10.x 만).

| 파일 | 내용 | 촬영 |
|---|---|---|
| `ci-actions.png` | GitHub Actions 실행 목록 | 12-07 |
| `k6-after-20rps.png` | k6 20 RPS 결과 (개선 후) | 12-07 |
| `conftest.png` | conftest verify 16/16, 최종 plan 15/15 | 12-07 |
| `ui-2-new.png` ~ `ui-7-mobile.png` | 재생성 뒤 운영(LB)에서 `tests/ui-e2e.mjs` 로 찍은 화면: 글 작성, 목록, 상세(참여 후), 두 사용자 채팅(주최·참여, XSS 문자열이 글자로 표시), 모바일 | 12-07 17:04 |
| `recreate-terraform.png` | 전체 재생성의 destroy plan → destroy(129초) → conftest 15/15 → apply(151초) → 재생성 뒤 plan No changes. 실제 출력에서 resource 줄만 남김 | 12-07 |
| `recreate-restore-verify.png` | `restore-full` 출력(EXPECT 와 테이블별 일치, 업로드 6개), 이미지 6개 × LB 8회 모두 200, 새 이미지 8회 200, 관리 경로 404 | 12-07 |
| `prometheus-targets.png` | 재생성 뒤 Prometheus 대상 11개 모두 UP, 앱은 관리 포트 **8081** | 12-07 17:0x |
| `prometheus-alerts.png` | 알림 규칙 8개 그룹 전체, Watchdog 만 firing(정상) | 12-07 17:0x |

Discord 알림·healthchecks.io 화면은 사용자 계정이라 사용자가 찍는다(`discord-*.png`, `healthchecks-*.png`).
