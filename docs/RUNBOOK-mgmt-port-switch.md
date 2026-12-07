# 런북: 앱 관리 포트(actuator) 8081 분리 전환

외부 검토에서 `/actuator/prometheus` 와 swagger 가 LB(8080)로 VPN 사용자 누구에게나 보인다는 지적을 받았다.
그래서 관리 기능을 8081 로 옮긴다. 8081 은 data 서브넷(Prometheus)만 들어올 수 있다.
상태 확인용 `/livez`·`/readyz` 는 서비스 포트 8080 에 남긴다.
코드는 2026-12-06 커밋, 운영 전환은 S4 24시간 관찰(12-07 15시쯤)이 끝난 뒤 한다.

> **완료 (2026-12-07).** 아래 단계별 전환 대신 전체 재생성(`docs/RUNBOOK-full-rebuild.md`, `evidence/recreate-2026-12-07.md`)으로 끝냈다.
> 새 클러스터에는 처음부터 새 이미지·관리 포트 8081·ACL 규칙 33 만 올라갔고, 규칙 30 은 재생성 전에 지웠다.
> 확인: LB 로 `/actuator/*`·swagger 404, `/readyz` 200, Prometheus 앱 대상 8081 up. `deploy.sh` 의 `app_ready` 도 `/readyz` 하나만 본다.
> 아래 "지금 상태", "해도 되는 것과 안 되는 것", "전환 순서"는 **전환 전 기록**으로 남겨 둔다. 지금은 모든 `deploy.sh` 명령을 써도 된다.
> 되돌리기는 여전히 유효하다. 다만 옛 이미지로 되돌리면 `/readyz` 가 없으므로 `app_ready` 도 함께 되돌려야 한다.

## 관리 포트를 정하는 곳: 서버의 `.env` (compose 가 아님)

관리 포트는 앱 서버의 `config/app/.env` 의 `MANAGEMENT_SERVER_PORT` 로 정한다. 값이 없으면 8080(옛 동작)이다.
이 값을 넣는 것은 **새 이미지를 올리는 `deploy.sh app` 하나뿐**이라, 이미지와 관리 포트가 항상 함께 바뀐다.

처음에는 compose 에 8081 을 고정했다. 그러면 `sentinel`·`egress-monitor` 배포가 서버의 compose 파일만 새것으로 바꾸고,
그 뒤 장애 전환(`db-promote` 등의 `docker compose up -d`)이 **옛 이미지를 8081 로 다시 띄운다.**
옛 이미지에는 `/readyz` 가 없고 8080 의 actuator 도 사라져, 준비 확인이 실패하고 Prometheus 수집도 끊긴다(외부 검토 지적, 로컬에서 재현).

## 전환 전 상태 (2026-12-06 기록)

| 위치 | 상태 |
|---|---|
| 운영 앱 (app-1·app-2) | **옛 이미지**, `.env` 에 `MANAGEMENT_SERVER_PORT` 없음 → 관리 기능 8080, `/readyz` 없음 |
| `config/app/compose.yml` | 관리 포트를 `.env` 에서 읽음(없으면 8080), swagger 끔 |
| `config/deploy.sh` 준비 확인 (`app_ready`) | 세 경로 중 하나면 통과: 8080 `/readyz`(새 이미지), 8080 `/actuator/health/readiness`(옛 이미지·8080), 8081 `/actuator/health/readiness`(옛 이미지·8081) |
| `config/monitoring/prometheus.yml` | **8080 유지**. 전환 단계 4에서 8081 로 바꿈 |
| ACL | 8080(규칙 30)만 열림. 단계 1에서 8081(규칙 33) 추가 |

조합별 확인 (2026-12-06, 운영과 같은 옛 이미지 `ecabd94-dirty-f61594ae` 와 새 이미지를 로컬에서 띄움):

| 이미지 + 관리 포트 | 8080 `/readyz` | 8080 actuator | 8081 actuator | `app_ready` | 지표 위치 |
|---|---|---|---|---|---|
| 옛 + 8080 (지금 운영) | 401 | 200 | — | 통과 | 8080 |
| 옛 + 8081 (정상 절차로는 안 생김) | 401 | 404 | 200 | 통과 | 8081 |
| 새 + 8081 (전환 후) | 200 | 404 | 200 | 통과 | 8081 |
| 새 + 8080 (`.env` 에 값이 없을 때) | 200 | 200 | — | 통과 | 8080 |

### 전환 전에 해도 되는 것과 안 되는 것 (기록, 지금은 해당 없음)

| 명령 | 전환 전 | 이유 |
|---|---|---|
| `db-promote` · `db-rejoin` · `db-switchover` | **해도 됨** | `.env` 는 `DB_HOST` 만 바꿈. 옛 이미지가 8080 그대로 다시 뜨고 준비 확인 통과 |
| `db` · `sentinel` · `egress-monitor` · `backup` · `pitr-*` | **해도 됨** | compose 파일은 바뀌어도 `.env` 에 관리 포트가 없어 8080 그대로. 앱 컨테이너를 다시 만들어도 같음. 단 `db` 는 새 알림 규칙 `UploadsNotShared` 도 올리므로, 공유 마운트가 없는 지금 앱 서버 두 대에 대해 5분 뒤 울린다(실제 상태가 맞음, `docs/RUNBOOK-full-rebuild.md` 의 재생성에서 해소) |
| `app` · `all` | **하지 말 것** | 새 이미지 + 8081 이 올라가는데 Prometheus 는 8080 을 수집하고 ACL 은 8081 을 막음 → `AppDown`, 지표 끊김. 전환 절차 안에서만 |
| `rotate-secret` | **하지 말 것** | 안에서 `deploy.sh app` 을 실행함. 급하면 전환을 먼저 하거나, 전환 절차 단계 0·1 을 먼저 하고 실행 |

옛 이미지는 Docker 헬스체크가 `/livez`(새 경로)가 아니라 이미지에 들어 있던 옛 경로를 쓰므로 영향이 없다.
섞인 조합(옛 + 8081)에서는 옛 헬스체크가 8080 actuator 를 보므로 Docker 상태가 `unhealthy` 로 나온다.
LB 는 HTTP 헬스체크를 쓰지 않고(`terraform/loadbalancer.tf`), 재시작 정책(`unless-stopped`)도 헬스 상태를 보지 않으므로 서비스에는 영향이 없다.

## 전환 순서

순서가 바뀌면 수집이 끊겨 가짜 `AppDown` 이 Discord 로 간다. 단계마다 확인하고 다음으로 넘어간다.

| 단계 | 할 일 | 확인 |
|---|---|---|
| 0 | Alertmanager 에서 `AppDown` 을 20분 동안 묶어 둔다(silence, 사유 "8081 전환"). 다른 알림은 그대로 둠 | silence 목록에 1건 |
| 1 | **phase 1 apply**: web ACL 에 규칙 33(8081, data 서브넷만) 추가. plan 은 "1 change, 규칙 추가만"이어야 함 | — |
| 2 | `config/deploy.sh app` — 한 대씩 새 이미지 + `.env` 에 `MANAGEMENT_SERVER_PORT=8081` | 각 서버 `ready`. LB 로 서비스 정상 |
| 3 | db-2 에서 8081 확인: `curl -s 10.10.1.11:8081/actuator/prometheus \| head -3` (두 대) | 지표가 나옴 |
| 4 | db-2 `config/monitoring/prometheus.yml` 의 앱 대상을 `:8081` 로 바꾸고 `docker compose exec prometheus kill -HUP 1`. 레포 파일도 같이 바꿔 커밋 | Prometheus targets 에서 app 2개 `up`, 대시보드에 새 `instance` 라벨(`:8081`) |
| 5 | LB 로 확인: `/actuator/prometheus`·`/swagger-ui/index.html`·`/v3/api-docs` 는 404, `/livez`·`/readyz`·API 는 200 | 결과를 증거로 저장 |
| 6 | silence 해제 | 울리는 알림 없음 |
| 7 | **phase 2**: ACL 규칙 30(8080, data 서브넷) 삭제 apply. `app_ready` 에서 옛 이미지용 두 경로 삭제. 이 런북의 "하지 말 것" 표 정리 | Prometheus 수집 유지, 정책 검사 통과 |
| 8 | 문서 정리: CLAUDE.md·README.md 의 "전환 전" 문구, `.claude/skills/verify` 의 확인 경로를 `/readyz` 로 | — |

## 되돌리기

이미지와 관리 포트를 **함께** 되돌린다. 이미지 태그만 바꾸면 "옛 + 8081" 조합이 되어 수집이 끊긴다.

1. 되돌릴 서버의 `config/app/.env` 에서 `APP_IMAGE_TAG` 를 옛 태그로, `MANAGEMENT_SERVER_PORT` 줄을 지우거나 8080 으로 바꾼다.
2. `cd /opt/gbchat/config/app && docker compose up -d`. 준비 확인은 8080 `/actuator/health/readiness`.
3. 두 대 모두 되돌렸으면 Prometheus 대상도 `:8080` 으로 되돌리고 reload. 한 대만 되돌린 상태는 오래 두지 않는다(한쪽이 `AppDown`).
4. ACL 규칙 30 을 이미 지웠다면(phase 2 뒤) 다시 추가해야 8080 수집이 된다.

단계 2에서 새 이미지가 준비되지 않으면 `deploy.sh` 가 그 서버에서 멈춘다. 다른 한 대는 옛 이미지로 계속 서비스한다.
그 서버만 위 1~2 로 되돌린 뒤 원인을 고친다.

대시보드는 `instance` 라벨이 바뀌어 전환 시점 앞뒤로 선이 나뉜다. S1·S4 증거 화면은 전환 전에 찍어 두었다(`evidence/grafana/`).
