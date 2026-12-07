# GroupBuy Chat — 동네 공동구매 실시간 채팅

> 인프라 설계 및 구축 (2026학년도 2학기) 최종 과제 · 개인 과제

동네 이웃끼리 **공동구매를 모집하고, 참여자끼리 실시간으로 채팅**하는 서비스입니다.
마감 직전에 참여·채팅 요청이 몰리는 특성을 견디는 인프라를 설계하고, DKU Solid Cloud(Apache CloudStack)에 Terraform으로 구축해 부하·장애·보안 사고 시나리오로 검증했습니다.

- 리포트: [`docs/REPORT.pdf`](docs/REPORT.pdf) (41쪽) · 본문 원본 [`docs/REPORT.md`](docs/REPORT.md)
- 요구사항·SLO: [`docs/REQUIREMENTS.md`](docs/REQUIREMENTS.md) · 비용: [`docs/COST.md`](docs/COST.md) · 런북: [`docs/`](docs/)
- 시나리오: [S1 새벽 MySQL 주 서버 정지](scenarios/S1-db-outage.md) · [S4 비정상 외부 통신·시크릿 유출 의심](scenarios/S4-egress-secret-leak.md)
- AI 활용 기록: [`ai-log.md`](ai-log.md) · 코드 출처와 라이선스: [`THIRD_PARTY.md`](THIRD_PARTY.md)

## 핵심 수치

SLO는 가용성 99.5%/30일, 조회 p95 ≤ 300ms, 쓰기·채팅 전달 p95 ≤ 500ms, 오류율 < 0.5%입니다. 앱 서버·MySQL 장애와 시점 복구는 설계 목표 부하(20 RPS · WebSocket 300 · 메시지 약 2개/초)를 건 채 측정했습니다.

| 항목 | 결과 | 근거 |
|---|---|---|
| 처리량 | 145 RPS까지 오류 0 (설계 목표 20 RPS의 7배), 서버 p95 31~33ms | [`load-test`](evidence/load-test-2026-12-04.md) |
| 병목 개선 | 조회 p95 553ms → 65ms (목록 N+1·페이지·인덱스) | 같은 파일 |
| 앱 서버 장애 | 재연결 4.3초, HTTP 9,701건 중 실패 1 | [`failover`](evidence/failover-2026-12-05.md) E1 |
| MySQL 주 서버 장애 | 복구 약 92초(알림 규칙 발화 직후 승격, Discord 기준 약 2분), 잃은 쓰기 1건 | S1 |
| 실수로 지운 데이터 | 시점 복구 약 7분, 잃은 데이터 0 | [`backup-pitr`](evidence/backup-pitr-2026-12-05.md) |
| 비정상 외부 통신 감지 | 없음 → 규칙 발화 18초 | S4 |
| 전체 재생성 + 백업 복원 | RTO 28분 52초, 데이터 손실 0 | [`recreate`](evidence/recreate-2026-12-07.md) |

## 구성

```
                       사용자 (학내 VPN)
                             │ :80
   ┌─────────────────────────▼──────────────────────────┐   관리용 공인 IP :2201·:2202
   │ VPC 가상 라우터 2대 (Redundant) · LB (leastconn)     │   (app 서버 SSH, 관리자 대역만)
   └───────────┬────────────────────────────────────────┘
 web 10.10.1.0/24   ACL: 송신은 VPC 내부·http·DNS·NTP만, 끝은 거부
   app-1  app-2      Spring Boot + 화면(Docker), 외부 통신 감시, Sentinel(app-1)
 data 10.10.2.0/24  ACL: web 서브넷에서만 접근, 외부 인바운드 없음, 끝은 거부
   db-1             MySQL 주 · Redis 주 · Sentinel
   db-2             MySQL·Redis 복제 · Sentinel · Prometheus·Alertmanager·Grafana
                    매일 백업 · 업로드 이미지 공유(NFS)
                      └→ Discord(알림), healthchecks.io(알림 경로 자체 감시)
```

| 항목 | 내용 |
|---|---|
| 자원 | VM 4대 (Custom 1 vCPU / 2GiB, 디스크 15GB). 과제용 할당량 **vCPU 4 · 메모리 8GiB · 디스크 60GB**를 100% 사용 |
| 이중화 | 앱 2대(N+1) + LB, 가상 라우터 2대, MySQL 주·복제(GTID, 수동 승격 도구·런북), Redis 주·복제 + Sentinel 3개(자동 전환) |
| 채팅 | 메시지는 MySQL에 저장(원본)한 뒤 Redis Pub/Sub으로 모든 앱 서버에 전파. Redis 장애 중 놓친 방은 복구 뒤 다시 불러오게 신호 |
| 모니터링 | Prometheus가 앱·node·MySQL·Redis 지표 수집, 알림 규칙 7개 그룹 → Alertmanager → Discord |
| 백업·복구 | 매일 04:00 덤프(7일 보관) + binlog 시점 복구(`deploy.sh pitr*`), 전체 재생성 런북 |
| 배포 | `config/deploy.sh`: 이미지를 노트북에서 빌드해 전달, 앱 서버를 한 대씩 교체 |

배포 중 실제로 부딪힌 DKU 환경의 제약(provider 0.7.0의 nil 오류, VPC MTU 1450, ACL에 송신 기본 거부 없음, LB가 요청마다 연결을 닫음)과 대응은 리포트 3.2절과 [`CLAUDE.md`](CLAUDE.md)에 있습니다.

## 보안과 DevSecOps

- **CI** ([`.github/workflows/ci.yml`](.github/workflows/ci.yml), push·PR마다): terraform `fmt`·`validate`·tflint·Trivy config(IaC·Dockerfile)·`conftest verify`, 백엔드 빌드·테스트, gitleaks(커밋 이력 전체)
- **Policy as Code** ([`terraform/policy/terraform.rego`](terraform/policy/terraform.rego), 정책 테스트 포함): plan JSON에서 12가지를 막습니다.
  SSH 전체 공개·공인 22번 포워딩, DB 서브넷 외부 인바운드, 앱 서버 외부 https 송신, 관리 포트(8081) 노출, 서브넷 송신 기본 거부 누락, 예산 초과, 허용되지 않은 VM 크기·Custom 크기 누락, SSH 키 누락, `expunge` 누락, 태그 누락
- **시크릿**: 운영 비밀 값은 `config/.env.prod`(gitignore)에만 두고 첫 실행 때 무작위 생성합니다. 교체 도구 `deploy.sh rotate-secret`(DB 비밀번호 무중단). 커밋 전 gitleaks 훅(`git config core.hooksPath .githooks`)
- **정적 분석 결과**: [`evidence/static-analysis/`](evidence/static-analysis/) (trivy·checkov·hadolint·tflint·conftest 원본 출력과 조치 기록)

## 재현 방법

학내 VPN에 연결한 노트북에서 합니다. CloudStack 키는 환경변수(`CLOUDSTACK_API_KEY`, `CLOUDSTACK_SECRET_KEY`)로만 넣습니다.

```bash
# 0) 준비: SSH 키(~/.ssh/gbchat_ed25519), 패치한 provider 빌드(terraform/provider-patch/README.md)
export TF_CLI_CONFIG_FILE=~/.terraform-dev/dev.tfrc
cd terraform && cp terraform.tfvars.example terraform.tfvars   # admin_cidrs를 VPN 주소로

# 1) 인프라: plan → 정책 검사 → 사람이 확인 → apply
terraform init && terraform plan -out tfplan
terraform show -json tfplan > tfplan.json
docker run --rm -v "$PWD:/project" -w /project openpolicyagent/conftest:latest test tfplan.json -p policy
terraform apply tfplan                      # cloud-init 완료까지 약 3분

# 2) 서비스: 비밀 값은 config/.env.prod에 처음 실행 때 무작위 생성
#    (DISCORD_WEBHOOK_URL, HEALTHCHECK_PING_URL 만 직접 넣음)
cd .. && config/deploy.sh db && config/deploy.sh sentinel && config/deploy.sh app
config/deploy.sh status

# 3) 확인: 스모크 테스트, 부하 시험
node tests/e2e-smoke.mjs http://<LB 주소>
BASE=http://<LB 주소> RATE=20 k6 run tests/load/k6-mixed.js   # Docker 안에서 돌리지 않음

# 정리: terraform destroy (expunge=true 로 디스크까지 반환)
```

백업에서 되살리기와 전체 재생성은 [`docs/RUNBOOK-full-rebuild.md`](docs/RUNBOOK-full-rebuild.md), MySQL 주 서버 장애 대응은 [`docs/RUNBOOK-mysql-failover.md`](docs/RUNBOOK-mysql-failover.md)를 따릅니다.

## 로컬 실행

필요 도구: Docker (Docker Desktop)

```bash
cp .env.example .env          # 값을 원하는 비밀번호로 수정
docker compose up -d --build  # MySQL + Redis + 백엔드
node tests/e2e-smoke.mjs      # API·WebSocket 스모크 테스트 (Node 22+)
# 브라우저: http://localhost:8080
```

브라우저 시나리오 테스트(사용자 2명 가입 → 공동구매 작성·참여 → 실시간 채팅, XSS 확인)는 `tests/ui-e2e.mjs`(Playwright)로 실행합니다. Java 21이 있다면 `cd app/backend && ./gradlew build`로 백엔드만 빌드·테스트할 수 있습니다.

| 환경변수 | 설명 | 기본값 |
|---|---|---|
| `DB_URL`, `DB_USERNAME`, `DB_PASSWORD` | MySQL 접속 정보 | — |
| `REDIS_HOST`, `REDIS_PORT`, `REDIS_PASSWORD` | Redis 접속 정보 | `localhost`, `6379`, 없음 |
| `JWT_SECRET` | JWT 서명 키 (32바이트 이상, **필수**) | — |
| `CORS_ALLOWED_ORIGINS` | 프론트엔드 주소 (쉼표로 여러 개) | `http://localhost:5173` |
| `STORAGE_DIR` | 업로드 이미지 저장 경로 | `./uploads` |

실제 값은 `.env`나 서버 환경변수로만 넣고 저장소에 커밋하지 않습니다(`.gitignore`로 차단).

## 주요 기능

| 기능 | API |
|---|---|
| 회원가입 / 로그인 (JWT) | `POST /api/v1/auth/signup`, `POST /api/v1/auth/login`, `GET /api/v1/auth/me` |
| 공동구매 모집 (작성 시 채팅방 자동 생성) | `GET·POST /api/v1/group-buying`, `GET·PUT·DELETE /api/v1/group-buying/{id}`, `POST /{id}/join`, `POST /{id}/leave`, `GET /{id}/participants`, `GET /my`, `POST /images` |
| 채팅방 (소모임 / 공동구매) | `GET·POST /api/v1/chatrooms`, `GET /{id}`, `POST /{id}/join`, `POST /{id}/leave`, `GET /{id}/messages`, `GET /{id}/messages/recent`, `GET /{id}/participants`, `POST /{id}/kick/{memberId}`, `POST /{id}/transfer/{memberId}`, `GET /my` |
| 실시간 채팅 (STOMP) | 연결 `/ws` (SockJS) · 전송 `/app/chat/message`, `/app/chat/enter`, `/app/chat/leave` · 구독 `/topic/chatroom/{id}` |
| 운영 | 상태 확인 `GET /livez`, `/readyz` (8080). 지표 `/actuator/prometheus`는 관리 포트 8081에서 Prometheus만 (LB로는 안 보임) |

API 문서(Swagger UI)는 로컬 실행에서만 `http://localhost:8080/swagger-ui/index.html`로 볼 수 있습니다(운영에서는 끔).

## 코드 출처

애플리케이션의 **채팅·공동구매 기능은 본인이 팀 프로젝트에서 담당해 작성한 코드**를 옮겨 온 것입니다. 담당 강사님께 개인 과제 활용 허락을 받았습니다.

- 원본 저장소: [prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_BE](https://github.com/prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_BE) (`develop`, 커밋 `cf31745`)
- 본인 담당: 실시간 채팅(STOMP WebSocket), 소모임/공동구매 채팅방, 공동구매 모집. 원본의 Redis 최근 메시지 캐시는 장애 시험에서 메시지 누락을 일으켜 없앴습니다(리포트 2.4).
- 팀원이 담당했던 회원·보안·파일 저장 부분은 원본을 쓰지 않고 최소 기능으로 새로 작성했습니다. 프론트엔드와 인프라 코드도 새로 작성했습니다.
- 파일별 출처, 변경 내역, 오픈소스 라이선스는 [`THIRD_PARTY.md`](THIRD_PARTY.md)에 정리했습니다.

## 저장소 구조

```
├─ README.md            소개, 핵심 수치, 재현 방법
├─ CLAUDE.md            작업 지침 (구조, DKU 환경의 함정, 제약)
├─ THIRD_PARTY.md       코드 출처, 오픈소스 라이선스
├─ ai-log.md            AI 활용 기록 (맡긴 일, AI가 틀린 부분, 확인 방법)
├─ docker-compose.yml   로컬 실행 (MySQL + Redis + 백엔드)
├─ app/backend/         Spring Boot 백엔드
├─ app/frontend/        화면 (바닐라 JS, 백엔드 jar에 포함)
├─ terraform/           인프라 코드, policy/ (Conftest 정책), provider-patch/
├─ config/              deploy.sh, 서버별 compose·설정, 모니터링, 백업, 보안 감시
├─ tests/               스모크·화면·부하·장애 주입 도구
├─ .github/workflows/   CI
├─ scenarios/           시나리오 S1·S4 상세
├─ evidence/            측정·시험 기록, 캡처, 정적 분석 출력
└─ docs/                REPORT.pdf·REPORT.md, 요구사항·SLO, 비용, 런북
```
