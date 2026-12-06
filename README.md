# GroupBuy Chat — 동네 공동구매 실시간 채팅

> 인프라 설계 및 구축 (2026학년도 2학기) 최종 과제 · 개인 과제

동네 이웃끼리 **공동구매를 모집하고, 참여자끼리 실시간으로 채팅**하는 서비스입니다.
마감 직전에 참여·채팅 요청이 몰리는 특성이 있어, 이를 견디는 인프라를 설계하고 Terraform 으로 구축합니다.

- 공개 저장소: _(공개 후 주소 기입 — 가산점 +2)_
- 리포트: [`docs/REPORT.md`](docs/REPORT.md) _(작성 예정)_
- 시연 영상: _(링크 기입 예정)_

## 코드 출처

애플리케이션의 **채팅·공동구매 기능은 본인이 팀 프로젝트에서 담당해 작성한 코드**를 옮겨 온 것입니다. 담당 강사님께 개인 과제 활용 허락을 받았습니다.

- 원본 저장소: [prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_BE](https://github.com/prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_BE) (`develop`, 커밋 `cf31745`)
- 본인 담당: 실시간 채팅(STOMP WebSocket), Redis 메시지 캐시, 소모임/공동구매 채팅방, 공동구매 모집
- 팀원이 담당했던 회원·보안·파일 저장 부분은 원본을 쓰지 않고 최소 기능으로 새로 작성했습니다. 프론트엔드와 인프라 코드도 새로 작성했습니다.
- 파일별 출처, 변경 내역, 오픈소스 라이선스는 [`THIRD_PARTY.md`](THIRD_PARTY.md)에 정리했습니다.

## 주요 기능

| 기능 | API |
|---|---|
| 회원가입 / 로그인 (JWT) | `POST /api/v1/auth/signup`, `POST /api/v1/auth/login`, `GET /api/v1/auth/me` |
| 공동구매 모집 (작성 시 채팅방 자동 생성) | `GET·POST /api/v1/group-buying`, `GET·PUT·DELETE /api/v1/group-buying/{id}`, `POST /{id}/join`, `POST /{id}/leave`, `GET /{id}/participants`, `GET /my`, `POST /images` |
| 채팅방 (소모임 / 공동구매) | `GET·POST /api/v1/chatrooms`, `GET /{id}`, `POST /{id}/join`, `POST /{id}/leave`, `GET /{id}/messages`, `GET /{id}/messages/recent`, `GET /{id}/participants`, `POST /{id}/kick/{memberId}`, `POST /{id}/transfer/{memberId}`, `GET /my` |
| 실시간 채팅 (STOMP) | 연결 `/ws` (SockJS) · 전송 `/app/chat/message`, `/app/chat/enter`, `/app/chat/leave` · 구독 `/topic/chatroom/{id}` |
| 운영 | 상태 확인 `GET /livez`, `/readyz` (8080). 지표 `/actuator/prometheus` 는 관리 포트 8081 에서 Prometheus 만 (LB 로는 안 보임). 운영 swagger 끔. 전환 전 운영 이미지는 8080 의 `/actuator/health/*` (`docs/RUNBOOK-mgmt-port-switch.md`) |

API 문서(Swagger UI): `http://<서버>/swagger-ui/index.html`

## 구성

- 프론트엔드: HTML/CSS/JavaScript (빌드 도구 없음, `app/frontend`) — 백엔드 jar 에 포함되어 같은 주소에서 제공
  - 화면: 공동구매 목록·작성·상세·참여, 소모임 채팅방, 실시간 채팅, 내 활동
  - WebSocket 끊김 시 자동 재연결 (서버 1대 장애 시 다른 서버로 다시 연결)
- 백엔드: Java 21, Spring Boot 3.5 (Web, WebSocket/STOMP, JPA, Security, Actuator)
- 데이터: MySQL 8.4, Redis 7
- 인프라: DKU Solid Cloud (Apache CloudStack) · Terraform (`terraform/`)

### 인프라 설계 (Terraform, 배포 전)

```
                 [사용자 / VPN]
                       │
     공인 IP ①  :80    │            공인 IP ②  :2201, :2202 (SSH, 관리자 대역만)
          ┌────────────▼───────────────────────────┐
          │  VPC 가상 라우터 (Redundant: 2대)       │  LB = leastconn (WebSocket 장시간 연결)
          └──────┬───────────────────────┬─────────┘
   web 10.10.1.0/24 (ACL)                │
     ┌──────────┐  ┌──────────┐          │
     │  app-1   │  │  app-2   │  Spring Boot + 프론트 (Docker)
     └────┬─────┘  └────┬─────┘          │
   data 10.10.2.0/24 (ACL: web 서브넷에서만 3306·6379·22 허용, 외부 차단)
     ┌──────────────────┐  ┌────────────────────────────────────┐
     │ db-1             │─▶│ db-2                               │
     │ MySQL·Redis 주   │  │ MySQL·Redis 복제, Prometheus·Grafana│
     └──────────────────┘  └────────────────────────────────────┘
```

| 항목 | 내용 |
|---|---|
| 자원 | VM 4대 (Small 1 vCPU / 2GiB, 디스크 15GB) — 과제용 예산 **vCPU 4 · 메모리 8GiB · 디스크 60GB** |
| 네트워크 분리 | web / data 서브넷, 서브넷별 ACL, DB 는 공인 IP 없음, SSH 는 app-1 경유 |
| 이중화 | 앱 2대 + LB, VPC 가상 라우터 2대(Redundant), MySQL·Redis 복제 |
| VM 보안 | cloud-init 으로 기본 비밀번호(ubuntu/ubuntu) 로그인 차단, SSH 키 전용, fail2ban |
| 코드 점검 | `terraform fmt`·`validate`, tflint, Trivy, **Policy as Code(Conftest) 5종** |
| 자동화 | GitHub Actions: Terraform 검사 · 백엔드 빌드/테스트 · gitleaks (push 마다) |

> 측정 수치(부하, 페일오버, SLO, 백업·복구)는 배포 후 추가합니다.

### Terraform 실행

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # admin_cidrs(VPN 대역) 수정
# 키는 환경변수로만: CLOUDSTACK_API_KEY, CLOUDSTACK_SECRET_KEY
terraform init
terraform plan -out tfplan
terraform show -json tfplan > tfplan.json
conftest test tfplan.json -p policy           # 정책 검사 (Docker: openpolicyagent/conftest)
terraform apply tfplan
terraform destroy                             # 정리 (expunge=true 로 디스크까지 반환)
```

| 정책 (`terraform/policy/terraform.rego`) | 막는 것 |
|---|---|
| SSH 전체 공개 금지 | ACL 에서 22번을 0.0.0.0/0 에 허용, 공인 22→22 포워딩 |
| DB 외부 노출 금지 | data 서브넷 ACL 에 0.0.0.0/0 인바운드 |
| 예산 | vCPU 4 / 메모리 8GiB / 루트 디스크 60GB 초과 |
| SSH 키 필수 | keypair 없는 VM (기본 비밀번호 로그인 위험) |
| expunge 필수 | destroy 후 디스크가 남아 할당량을 차지하는 VM |

## 로컬 실행

필요 도구: Docker (Docker Desktop)

```bash
cp .env.example .env          # 값을 원하는 비밀번호로 수정
docker compose up -d --build  # MySQL + Redis + 백엔드
node tests/e2e-smoke.mjs      # API·WebSocket 스모크 테스트 (Node 22+)
# 브라우저: http://localhost:8080
```

브라우저 시나리오 테스트(사용자 2명 가입 → 공동구매 작성·참여 → 실시간 채팅, XSS 확인)는 `tests/ui-e2e.mjs`(Playwright)로 실행합니다.

Java 21 이 설치되어 있다면 백엔드만 직접 빌드할 수도 있습니다.

```bash
cd app/backend
./gradlew build               # 컴파일 + 테스트
```

### 환경변수

| 이름 | 설명 | 기본값 |
|---|---|---|
| `DB_URL`, `DB_USERNAME`, `DB_PASSWORD` | MySQL 접속 정보 | — |
| `REDIS_HOST`, `REDIS_PORT`, `REDIS_PASSWORD` | Redis 접속 정보 | `localhost`, `6379`, 없음 |
| `JWT_SECRET` | JWT 서명 키 (32바이트 이상, **필수**) | — |
| `CORS_ALLOWED_ORIGINS` | 프론트엔드 주소 (쉼표로 여러 개) | `http://localhost:5173` |
| `STORAGE_DIR` | 업로드 이미지 저장 경로 | `./uploads` |

실제 값은 `.env`나 서버 환경변수로만 넣고 저장소에 커밋하지 않습니다(`.gitignore`로 차단).

## 스모크 테스트 결과 (로컬, docker compose)

`node tests/e2e-smoke.mjs` — 2026-12-01 실행, **11/11 통과**

| 항목 | 결과 |
|---|---|
| 헬스체크, 회원가입·로그인 2명 | 통과 |
| 공동구매 작성 + 채팅방 자동 생성, 비회원 목록 조회, 참여 | 통과 |
| 비로그인 메시지 조회 차단 (401) | 통과 |
| WebSocket 메시지 전송 → 다른 사용자 수신 | 통과 (100ms) |
| Redis 최근 메시지 조회 | 통과 |

## 저장소 구조

```
├─ README.md            소개, 구성, 실행 방법
├─ THIRD_PARTY.md       코드 출처, 오픈소스 라이선스
├─ ai-log.md            AI 활용 기록
├─ docker-compose.yml   로컬 실행 (MySQL + Redis + 백엔드)
├─ app/backend/         Spring Boot 백엔드
├─ app/frontend/        프론트엔드 (HTML/CSS/JS, 백엔드 jar 에 포함)
├─ terraform/           인프라 코드, policy/ (Conftest 정책)
├─ config/              서버 설정 (Nginx, 모니터링 등)
├─ tests/               스모크·UI·부하 테스트
├─ .github/workflows/   CI (Terraform 검사, 빌드, 시크릿 스캔)
├─ scenarios/           시나리오별 대응 기록
├─ evidence/            캡처
└─ docs/                REPORT.md, REPORT.pdf
```
