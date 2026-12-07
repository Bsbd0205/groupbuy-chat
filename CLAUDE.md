# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 프로젝트 개요

동네 공동구매 + 실시간 채팅 서비스. "인프라 설계 및 구축" 기말 개인 과제로, 앱 자체보다 **DKU Solid Cloud(Apache CloudStack)에 Terraform으로 구축·측정·장애 대응하는 인프라**가 평가 핵심이다. 채팅·공동구매 코드는 팀 프로젝트에서 본인 담당분을 이관한 것이고(출처는 `THIRD_PARTY.md`), 회원·보안·파일 저장·프론트엔드·인프라는 새로 작성했다. 문서와 주석은 한국어로 쓴다.

## 명령어

```bash
# 로컬 전체 실행 (MySQL 8.4 + Redis 7 + 백엔드) → http://localhost:8080
cp .env.example .env
docker compose up -d --build

# 백엔드 (app/backend, Java 21) — Windows 에서는 gradlew.bat
./gradlew build                                   # 컴파일 + 테스트 (CI 와 동일)
./gradlew test --tests 'com.groupbuychat.GroupBuyChatApplicationTests'   # 단일 테스트
# 로컬에 Java 가 없으면: docker run --rm -v "$PWD/app:/app" -w /app/backend gradle:8.14-jdk21 gradle test
./gradlew bootRun --args='--spring.profiles.active=local'                # H2 파일 DB, Redis 는 compose 로

# 엔드투엔드 (배포 대상 주소를 인자로)
node tests/e2e-smoke.mjs [BASE_URL] [BASE_URL2]   # API + STOMP 스모크, Node 22+, 의존성 없음. BASE_URL2 를 주면 guest 가 그 서버에 붙어 서버 간 전달 확인
BASE=http://... node tests/ui-e2e.mjs             # Playwright 사용자 2명 시나리오 (npm i playwright 필요)
BASE=http://... RATE=20 k6 run tests/load/k6-mixed.js   # 부하 테스트 (API + WebSocket 채팅, SLO 임계값). Docker 안에서 돌리지 말 것(아래)
python tests/load/conn-rate.py http://.../livez   # 초당 새 연결 수별 실패율 (부하 경로 점검)

# Terraform (terraform/) — CI 가 검사하는 항목
terraform fmt -check -recursive
export TF_CLI_CONFIG_FILE=~/.terraform-dev/dev.tfrc   # plan/apply 는 패치한 provider 로 (아래 '인프라' 참고)
terraform init -backend=false && terraform validate   # ~/.ssh/gbchat_ed25519.pub 이 있어야 validate 통과
tflint --init && tflint
docker run --rm -v "$PWD:/project" -w /project openpolicyagent/conftest:latest verify -p policy   # 정책 단위 테스트
conftest test tfplan.json -p policy                # 실제 plan 에 정책 적용
```

CI(`.github/workflows/ci.yml`)는 push/PR마다 terraform(fmt·validate·tflint·Trivy config·conftest verify), backend(`./gradlew build`), gitleaks(전체 이력)를 돌린다. Trivy는 Dockerfile도 검사하므로 HIGH/CRITICAL이 나오면 CI가 실패한다.

## 아키텍처

### 백엔드 (`app/backend`, Spring Boot 3.5)

- `domain/{chatroom,groupbuying,member}` 는 controller → service → repository → entity 구조. `global/` 에는 보안, 설정, 공통 응답, 파일 저장이 있다.
- **응답·예외 규약:** REST 응답은 `RsData<T>(resultCode, msg, data)` 이고, `resultCode` 앞부분(예: `"404-1"`)이 그대로 HTTP 상태 코드가 된다. 오류는 `throw new ServiceException("403-1", "...")` 로 던지고 `GlobalExceptionHandler` 가 변환한다.
- **인증이 두 갈래다.**
  - REST: `JwtAuthenticationFilter` 가 Bearer 토큰을 검증하고, 컨트롤러에서는 `Rq.getActor()` 로 현재 사용자를 얻는다.
  - STOMP: HTTP 필터는 `/ws/**` 를 통과시키고, `WebSocketConfig` 의 CONNECT 인터셉터가 JWT를 검증해 `userId`·`nickname` 을 **WebSocket 세션 속성**에 넣는다. `@MessageMapping` 핸들러는 클라이언트가 보낸 값이 아니라 이 세션 속성만 믿는다.
- **경로별 인가 규칙은 `SecurityConfig` 한 곳에 모여 있다.** 새 엔드포인트나 정적 파일 경로를 추가하면 여기에 반영해야 한다. 기본값은 `authenticated()` 이고, 비회원 GET 허용 규칙보다 로그인 필요 GET 규칙이 먼저 와야 한다(순서 의존).
- **채팅 메시지 흐름:** `/app/chat/message` → `ChatMessageService` 가 MySQL에 저장 → `ChatBroadcaster.broadcast()`. `/messages/recent`(최신순 최대 100개)와 `/messages` 모두 DB에서 읽는다. 예전의 Redis 최근 메시지 캐시는 Redis 전환 중 저장에 실패한 메시지가 빠진 채 남아서 없앴다(2026-12-05 장애 시험). 캐시를 다시 넣으려면 장애 중 쓰기 실패를 어떻게 메울지부터 정해야 한다.
- 공동구매 글을 만들면 `GroupBuyingService` 가 `GROUP_PURCHASE` 타입 채팅방을 함께 만든다.
- **목록 API 는 반드시 페이지로**(기본 20, 최대 50, `hasNext`) 돌려주고, 글마다 붙는 값(작성자 닉네임, 메시지 수)은 글 단위 쿼리가 아니라 묶음 쿼리로 가져온다. 부하 테스트에서 목록 하나가 N+1 로 SLO 를 깼다(`GroupBuyingListQueryTest` 가 쿼리 수를 검사).
- **STOMP heart-beat 10초**(서버 broker, `stomp.js`, k6 모두. 처음 20초 → 장애 시험 뒤 10초). LB 가 50초 동안 조용한 연결을 끊는다. `stomp.js` 는 서버 신호가 25초 없으면 닫기 응답을 기다리지 않고 버린 뒤 재연결하며(응답 없는 서버 대비), 재연결되면 화면이 최근 메시지를 다시 불러온다(id 로 중복 제거).
- **다중 서버 브로드캐스트:** STOMP 브로커는 `enableSimpleBroker`(서버 메모리)라서, `/topic` 으로 직접 `convertAndSend` 하면 같은 서버 구독자에게만 간다. 채팅방 메시지는 반드시 `ChatBroadcaster.broadcast()` 로 보낸다: Redis 채널 `chat:broadcast` 에 발행 → 모든 서버의 `onMessage` 가 자기 구독자에게 전달. Redis 발행이 실패하면 같은 서버에만 직접 보내고 그 방을 기억했다가, Redis 가 돌아오면 `RESYNC` 신호를 발행한다(`resyncMissedRooms`, 2초마다). 화면은 RESYNC 를 받으면 최근 메시지를 다시 불러온다. 트랜잭션 안에서 호출하면 **커밋 뒤에** 보낸다(알림을 받은 화면이 곧바로 다시 조회하므로, 먼저 보내면 바뀌기 전 데이터를 읽는다).
- **Redis 는 없어도 앱이 떠야 한다.** 구독 컨테이너는 빈이 아니라 `ChatSubscriptionStarter` 가 만들어 앱 기동 후 재시도한다(빈으로 두면 Redis 없을 때 기동 실패). 연결은 Boot 자동 설정을 쓰고(`spring.data.redis.timeout` 적용), 끊긴 동안은 `REJECT_COMMANDS` 로 즉시 실패한다. Redis 호출은 캐시·전달 보조 용도이므로 실패해도 요청 전체가 실패하지 않게 감싼다.
- 프로필: 기본값 `prod`(환경변수로 MySQL·Redis 설정), `local`(H2 파일 DB), `test`(H2 메모리, `create-drop`, 테스트용 JWT 시크릿). `JWT_SECRET` 은 기본값이 없어서 test 외 프로필에서는 반드시 넣어야 한다.
- 운영용 엔드포인트: 상태 확인 `/livez`·`/readyz`(서비스 포트 8080, 컨테이너 헬스체크·deploy 준비 확인), 지표 `/actuator/prometheus`(관리 포트 8081, data 서브넷의 Prometheus 만). 운영 swagger 는 끔. 2026-12-07 전체 재생성으로 운영도 8081 로 전환됨(ACL 규칙 30 삭제). graceful shutdown 이 켜져 있다.

### 프론트엔드 (`app/frontend`)

- 빌드 도구 없는 바닐라 JS ES 모듈. `build.gradle` 의 `processResources` 가 `../frontend` 를 jar의 `static/` 으로 복사하므로 **백엔드와 같은 주소에서 제공**된다. Docker 빌드 컨텍스트가 `app/` 인 것도 이 때문이다.
- 해시 라우팅(`#/...`, `app.js` 의 `route()`), `api.js` 는 localStorage에 JWT를 저장하고 401이면 로그아웃 처리, `stomp.js` 는 외부 라이브러리 없이 직접 만든 STOMP 클라이언트다(SockJS raw 경로 `/ws/websocket`, 끊기면 자동 재연결).
- 사용자 입력은 반드시 `esc()` 로 이스케이프해서 렌더링한다. `ui-e2e.mjs` 가 XSS를 검사한다.

### 인프라 (`terraform/`, provider `cloudstack/cloudstack ~> 0.7.0`)

- Redundant VPC(가상 라우터 2대) 안에 web(10.10.1.0/24, app-1·app-2, 공인 LB `leastconn`)과 data(10.10.2.0/24, db-1 주 / db-2 복제·모니터링) 서브넷을 두고 서브넷별 ACL을 건다. VM은 Custom 오퍼링(1 vCPU/2GiB, `details` 로 지정), 루트 디스크 15GB, 사설 IP는 `cidrhost` 로 고정한다. SSH 는 app 서버만 관리용 공인 IP 2201·2202 로 열고, DB 는 app-1 을 거쳐 접속한다(`terraform output -raw ssh_config`).
- **DKU 에서 실제 배포로 확인한 함정 (코드에 반영됨, 되돌리지 말 것)**
  - provider 0.7.0 은 LB 규칙을 읽을 때 `listAutoScaleVmGroups` 를 부르는데 DKU 계정에서는 막혀 있어 nil 포인터로 죽는다. upstream 미수정이라 nil 체크를 넣은 빌드를 `~/.terraform-dev/cloudstack/` 에 두고 `dev.tfrc`(dev_overrides)로 쓴다. 패치와 빌드 방법은 레포의 `terraform/provider-patch/` (빌드 결과는 `~/.terraform-dev/cloudstack/`). CI 는 apply·LB 읽기를 하지 않아 레지스트리 버전으로 충분하다.
  - 고정 오퍼링(Small·Medium·Large·XLarge)은 루트 디스크가 20GB 로 고정되어 `root_disk_size` 가 무시된다(4대면 80GB 로 예산 초과). 그래서 Custom 오퍼링을 쓰고, 정책도 고정 오퍼링 디스크를 20GB 로 계산한다.
  - VPC 경로 MTU 가 1450 인데 VM 은 DHCP 로 1500 을 받아 큰 패킷이 조용히 버려진다(user-data 수신, apt, ssh 키 교환 실패). 일반 계정은 `updateNetwork privatemtu` 가 무시되므로 VM 에서 맞춘다: cloud-init `bootcmd` 로 MTU 1450, user-data 는 `base64gzip` 으로 줄여 패킷 하나에 들어가게 한다.
  - Docker 브리지 네트워크는 호스트 MTU 를 따르지 않고 1500 이다. compose 마다 `networks.default.driver_opts.com.docker.network.driver.mtu: "1450"` 을 넣는다(없으면 컨테이너의 외부 HTTPS 와 LB 를 거친 큰 업로드가 멈춤). host 네트워크 모드 서비스는 해당 없음.
  - VPN 은 NAT 되어 VPC 에는 출발지가 VPN 서버(`10.0.0.10`)로 보인다. `admin_cidrs` 는 이 주소 기준(로컬 `terraform.tfvars`).
  - LB(가상 라우터 haproxy)는 응답마다 `connection: close` 를 붙인다. 요청 1개 = 새 TCP 연결. 부하 테스트를 Docker Desktop 안에서 돌리면 WSL2 NAT 가 초당 40 연결부터 연결을 버리므로 k6 는 Windows 에서 직접 실행한다. PC 측 p95 에는 VPN 구간이 섞이고 그 크기가 측정 때마다 달랐으므로(health 만 부른 경로 확인 150~190ms, 20 RPS 시험 조회 65ms) SLO 는 서버 측 히스토그램과 함께 판정한다(`evidence/load-baseline-2026-12-04.md`).
  - Windows 에서는 `C:\Windows\System32\OpenSSH\ssh.exe` 를 쓴다. Git Bash 의 ssh 는 한글 사용자 폴더 경로를 못 읽는다.
- `templates/cloud-init.yaml.tftpl` 이 비밀번호 로그인 차단, SSH 하드닝, docker·node-exporter·fail2ban 설치를 맡는다.
- **DKU CloudStack ACL 은 송신에 기본 거부가 없다**(허용 규칙에 없는 포트도 나감, 2026-12-05 S4 에서 확인). 그래서 두 서브넷 ACL 끝에 `action = "deny"` 900번 규칙을 둔다. 앱 서버는 외부로 VPC 내부·http 80·DNS·NTP 만 나가고, 외부 https 는 data 서브넷만 쓴다(Discord·healthchecks). 새 송신이 필요하면 허용 규칙을 900 보다 작은 번호로 추가한다.
- `policy/terraform.rego`(Conftest)가 plan JSON에서 막는 것: SSH 0.0.0.0/0 공개 및 공인 22→22 포워딩, data 서브넷 외부 인바운드, web 서브넷 외부 443 송신 허용, 관리 포트(8081)를 data 서브넷 밖이나 LB 에 노출, 서브넷별 송신 기본 거부 누락, 예산 초과, 허용되지 않은 VM 크기·Custom 크기 누락, keypair 없는 VM, `expunge` 누락, 태그 누락(12가지). 규칙을 바꾸면 `terraform_test.rego` 에 위반 케이스 테스트도 같이 추가한다.

### 서비스 배포 (`config/`, `config/deploy.sh {all|db|sentinel|app|status|db-promote|db-rejoin|db-switchover|backup|db-rebuild|pitr-fetch|pitr|pitr-apply|egress-monitor|rotate-secret}`)

- db-1: MySQL 주 + Redis 주 / db-2: MySQL 복제(GTID) + Redis 복제 + Prometheus·Grafana / Sentinel 3개(db-1, db-2, app-1, quorum 2) / app-1·app-2: 백엔드. 앱은 Redis 를 Sentinel 로 찾는다. Redis 주 서버는 전환 뒤 db-2 에 있을 수 있다(되돌리지 않음). 지금 주 서버는 `redis-cli -p 26379 sentinel get-master-addr-by-name gbchat` 으로 확인한다.
- 이미지는 로컬에서 빌드해 `docker save | ssh docker load` 로 보내고 app 서버를 한 대씩 교체한다. 태그는 커밋 해시이고, 커밋 안 한 수정이 있으면 `-dirty-<변경 내용 해시>` 를 붙인다(`-dirty` 만 붙이면 두 번째 수정이 같은 태그라 서버가 새 이미지를 받지 않았다). 비밀 값은 `config/.env.prod`(gitignore, 첫 실행 때 무작위 생성)에만 있고 서버별로 필요한 값만 보낸다.
- Redis·Sentinel 설정 파일은 서버에 처음 한 번만 만든다. 페일오버 후 Sentinel 이 바꿔 쓴 상태를 덮어쓰지 않기 위해서다.
- MySQL 복제 서버의 `super_read_only` 를 compose 명령줄에 두면 첫 초기화 때 root 비밀번호 설정까지 막힌다. 그래서 복제를 연결한 뒤 `SET PERSIST` 로 켠다. healthcheck 는 `mysqladmin ping` 이 아니라 TCP 로 실제 로그인해서 판정한다(ping 은 인증 실패도 성공으로 본다).
- 모니터링: db-2 의 Prometheus 가 앱(`/actuator/prometheus`)·node·mysqld·redis exporter 를 수집하고 `monitoring/rules.yml`(SLO·RTO 기준 알림)을 평가한다. Grafana 대시보드는 `monitoring/grafana/dashboards/*.json` 을 프로비저닝(데이터소스 uid `prometheus` 고정). 알림은 Alertmanager → Discord(한글 템플릿 `alertmanager.tmpl`), 항상 울리는 `Watchdog` 은 1분마다 healthchecks.io 로 보내 알림 경로 자체의 장애를 감시한다. `DISCORD_WEBHOOK_URL`·`HEALTHCHECK_PING_URL` 은 사용자가 `.env.prod` 에 직접 넣는 값(자동 생성 안 함). 접속은 `ssh -N -L 3000:localhost:3000 -L 9090:localhost:9090 -L 9093:localhost:9093 gbchat-db-2`. 설정 파일은 배포 때 새로 풀리므로(새 inode) deploy 가 prometheus·grafana 를 재시작한다.
- `ensure_secrets` 는 서브셸에서 `umask 077` 을 쓴다. 셸 전체에 번지면 서버로 보내는 설정 파일이 600 이 되어 컨테이너가 못 읽는다.
- **백업·복구:** db-2 의 systemd 타이머가 매일 04:00 자기 MySQL 을 덤프한다(`config/backup`, 7일 보관, 성공 시각 → `BackupStale` 알림). 실수로 지운 데이터는 `pitr-fetch / pitr / pitr-apply` 로 노트북 Docker 에서 실수 직전까지 되살려 필요한 행만 `INSERT IGNORE` 한다(`config/pitr.sh`, `mysqlbinlog` 은 공식 이미지에 없어 `percona/percona-server:8.4`). 복제 서버를 다시 만들 때는 `db-rebuild`(옛 데이터 폴더는 이름만 바꿔 보존). 절차는 `docs/RUNBOOK-mysql-failover.md`.
- **앱 서버는 외부 https 가 막혀 Docker Hub 에서 받을 수 없다.** 앱 서버가 쓰는 외부 이미지(Sentinel 의 `redis:7-alpine`)는 db-1 에서 옮긴다(`deploy_sentinel`). 앱 서버에 새 외부 이미지를 쓰려면 같은 방식으로 옮긴다.
- **보안(S4):** 앱 서버의 허용 목록 밖 새 송신을 iptables 로 세어 `UnexpectedEgress` 알림(`config/security`, `deploy.sh app` 이 함께 설치). 시크릿 교체는 `CONFIRM=<키> deploy.sh rotate-secret DB_PASSWORD|JWT_SECRET`(DB 는 MySQL 이중 비밀번호로 무중단, JWT 는 모든 로그인 무효). 커밋 전 gitleaks 훅은 `git config core.hooksPath .githooks` 로 켠다(클론마다). `.gitleaks.toml` 은 기본 규칙에 없는 Discord 웹훅·healthchecks URL 규칙을 더하며 CI·훅이 함께 쓴다. 감시가 꺼지면 `EgressMonitorBroken`(연결 규칙·지표 갱신 시각).
- Git Bash 에서 Windows ssh 를 실행하면 `~/.ssh/config` 의 `Include` 가 한글 경로를 못 찾는다. VM 항목은 config 에 직접 넣고, 파일 ACL 은 현재 사용자만 갖게 한다(`icacls`).

## 반드시 지킬 제약

- **자원 예산은 vCPU 4 / 메모리 8GiB / 디스크 60GB 가 전부다.** 과제용으로 추가 신청한 분량이다. 같은 계정의 기존 VM(과제와 무관한 실습용)과 나머지 할당량은 건드리지 않는다. 예산은 `variables.tf` 검증과 Conftest 정책이 함께 강제한다.
- **`terraform apply`/`destroy` 는 직접 실행하지 않는다.** plan 결과를 사용자에게 보여 주고 확인을 받은 뒤 진행한다(CI에도 apply 단계가 없다). 클라우드 API는 VPN 안에서만 접근된다.
- CloudStack 키는 환경변수 `CLOUDSTACK_API_KEY` / `CLOUDSTACK_SECRET_KEY` 에서만 읽고, 값을 출력하거나 파일에 쓰지 않는다. `.env`, `*.tfvars`, `tfplan*`, `*.tfstate` 는 `.gitignore` 대상이며 커밋하지 않는다(gitleaks가 이력 전체를 검사한다).
- 줄바꿈은 LF(`.gitattributes`). `.bat` 파일만 CRLF.

## 기록 파일

- `ai-log.md`: 과제 제출물. AI에게 맡긴 일, AI가 틀린 부분, 확인 방법을 날짜별 표로 정리한다. 의미 있는 작업 단위를 끝내면 같은 형식으로 덧붙인다.
- `THIRD_PARTY.md`: 파일별 출처와 라이선스. 이관 코드를 고치거나 의존성을 추가하면 갱신한다.
- `docs/REQUIREMENTS.md`: 기획·요구사항과 SLO (측정값을 옆에 적음). `evidence/`: 측정·시험 기록(날짜별 파일, 공인 IP 는 적지 않음).
- `scenarios/`: 과제 시나리오(S1 장애, S4 보안 사고).
- `docs/REPORT.md`·`docs/REPORT.pdf`: 최종 리포트(제출본). PDF 는 저장소 밖의 빌드 도구(mermaid-cli·pandoc·Edge)로 만들었으므로, 본문을 고치면 PDF 도 다시 만들어 함께 커밋한다. `README.md` 의 수치는 리포트 요약과 같은 값을 쓴다.
