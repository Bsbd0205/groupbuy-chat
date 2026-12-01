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
| 운영 | `GET /actuator/health/liveness`, `/actuator/health/readiness`, `/actuator/prometheus` |

API 문서(Swagger UI): `http://<서버>/swagger-ui/index.html`

## 구성

```
[브라우저] ──HTTP/WebSocket──▶ [Spring Boot 백엔드] ──▶ [MySQL]  게시글·채팅방·메시지 영구 저장
                                        └──────────▶ [Redis]  최근 메시지 100개 캐시, 채팅방 참여자
```

- 백엔드: Java 21, Spring Boot 3.5 (Web, WebSocket/STOMP, JPA, Security, Actuator)
- 데이터: MySQL 8.4, Redis 7
- 인프라: Solid Cloud(단국대) · Terraform _(구성 예정, `terraform/`)_

> 인프라 아키텍처 구성도, 이중화·부하 분산 설계, 측정 수치는 구축 후 이 문서와 리포트에 추가합니다.

## 로컬 실행

필요 도구: Docker (Docker Desktop)

```bash
cp .env.example .env          # 값을 원하는 비밀번호로 수정
docker compose up -d --build  # MySQL + Redis + 백엔드
node tests/e2e-smoke.mjs      # 스모크 테스트 (Node 22+)
```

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
├─ app/frontend/        프론트엔드 (작성 예정)
├─ terraform/           인프라 코드, 정책 파일 (작성 예정)
├─ config/              서버 설정 (Nginx, 모니터링 등)
├─ tests/               스모크·부하 테스트
├─ scenarios/           시나리오별 대응 기록
├─ evidence/            캡처
└─ docs/                REPORT.md, REPORT.pdf
```
