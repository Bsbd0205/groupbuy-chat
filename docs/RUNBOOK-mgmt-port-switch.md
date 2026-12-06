# 런북: 앱 관리 포트(actuator) 8081 분리 전환

외부 검토에서 `/actuator/prometheus` 와 swagger 가 LB(8080)로 VPN 사용자 누구에게나 보인다는 지적을 받았다.
그래서 관리 기능을 8081 로 옮긴다. 8081 은 data 서브넷(Prometheus)만 들어올 수 있다.
상태 확인용 `/livez`·`/readyz` 는 서비스 포트 8080 에 남긴다.
코드는 2026-12-06 커밋, 운영 전환은 S4 24시간 관찰(12-07 15시쯤)이 끝난 뒤 한다.

## 지금 상태 (전환 전): 옛 이미지와 새 스크립트가 섞여 있다

| 위치 | 상태 | 안전장치 |
|---|---|---|
| 운영 앱 (app-1·app-2) | **옛 이미지**: 관리 기능이 8080, `/readyz` 없음 | — |
| `config/deploy.sh` 준비 확인 | `/readyz` 를 먼저, 실패하면 `/actuator/health/readiness` (`app_ready`) | 옛 이미지에서도 `db-promote`·`db-switchover`·배포가 그대로 동작 |
| `config/monitoring/prometheus.yml` | **8080 유지** | 전환 단계 4에서 8081 로 바꿈 |
| `config/app/compose.yml` | 8081 분리 설정 (`MANAGEMENT_SERVER_PORT`, swagger 끔) | `deploy.sh app` 을 돌려야만 적용됨 |
| ACL | 8080(규칙 30)만 열림 | 단계 1에서 8081(규칙 33) 추가 |

**전환 전에 하지 말 것:** `config/deploy.sh app`(또는 `all`). 새 이미지가 올라가면 Prometheus 가 8080 에서 지표를 못 찾아 `AppDown` 이 울린다.
`db-promote`·`db-switchover`·`db`·`sentinel` 배포는 해도 된다(앱 이미지와 수집 대상을 바꾸지 않음).

## 전환 순서

순서가 바뀌면 수집이 끊겨 가짜 `AppDown` 이 Discord 로 간다. 단계마다 확인하고 다음으로 넘어간다.

| 단계 | 할 일 | 확인 |
|---|---|---|
| 0 | Alertmanager 에서 `AppDown` 을 20분 동안 묶어 둔다(silence, 사유 "8081 전환"). 다른 알림은 그대로 둠 | silence 목록에 1건 |
| 1 | **phase 1 apply**: web ACL 에 규칙 33(8081, data 서브넷만) 추가. plan 은 "1 change, 규칙 추가만"이어야 함 | db-2 → app 8081 은 아직 닫혀 있어도 정상(앱이 안 열었음) |
| 2 | `config/deploy.sh app` — 한 대씩 새 이미지로 교체. 준비 확인은 `/readyz` 로 통과 | 각 서버 `ready`. LB 로 서비스 정상 |
| 3 | db-2 에서 8081 확인: `curl -s 10.10.1.11:8081/actuator/prometheus \| head -3` (두 대) | 지표가 나옴 |
| 4 | db-2 `config/monitoring/prometheus.yml` 의 앱 대상을 `:8081` 로 바꾸고 `docker compose exec prometheus kill -HUP 1`. 레포 파일도 같이 바꿔 커밋 | Prometheus targets 에서 app 2개 `up`, 대시보드에 새 `instance` 라벨(`:8081`) |
| 5 | LB 로 확인: `/actuator/prometheus`·`/swagger-ui/index.html`·`/v3/api-docs` 는 404, `/livez`·`/readyz`·API 는 200 | 결과를 증거로 저장 |
| 6 | silence 해제 | 울리는 알림 없음 |
| 7 | **phase 2**: ACL 규칙 30(8080, data 서브넷) 삭제 apply. `deploy.sh` 의 `app_ready` 에서 `/actuator/health/readiness` 대체 확인 삭제 | Prometheus 수집 유지, 정책 검사 통과 |
| 8 | 문서 정리: CLAUDE.md·README.md 의 운영 엔드포인트, `.claude/skills/verify` 의 확인 경로를 `/readyz` 로 | — |

## 되돌리기

- 단계 2에서 새 이미지가 준비되지 않으면 `deploy.sh` 가 그 서버에서 멈춘다. 다른 한 대는 옛 이미지로 계속 서비스한다.
  원인을 고친 뒤 다시 배포하거나, 옛 이미지 태그로 `APP_IMAGE_TAG` 를 되돌려 `docker compose up -d`.
- 단계 4 뒤 수집이 안 되면 대상을 `:8080` 으로 되돌리면 안 된다(새 이미지의 8080 에는 지표가 없음). ACL 규칙 33 과 앱 8081 포트 공개(`docker ps`)를 확인한다.
- 대시보드는 `instance` 라벨이 바뀌어 전환 시점 앞뒤로 선이 나뉜다. S1·S4 증거 화면은 전환 전에 찍어 두었다(`evidence/grafana/`).
