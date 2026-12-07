# S4 보안 사고: 앱 서버의 비정상 외부 통신과 시크릿 유출 의심

> 카드: "비정상 외부 통신과 시크릿 유출이 의심된다" (보안 엔지니어, SRE)
> 재현: 2026-12-05 14:14~15:21. 원본 기록: 결과 폴더 `2026-12-05/s4/` (타임라인, tcpdump, k6, terraform 출력)
> **안전 규칙:** 실제 시크릿은 쓰지 않았다. 유출 값은 실행 때 만든 가짜 문자열(`DUMMY_S4_…`)이고, 목적지는 문서용 예약 주소
> `203.0.113.10`(TEST-NET-3, RFC 5737)이라 인터넷 어디에도 닿지 않는다. 시크릿 교체만 실제로 했다(유출을 가정한 대응 훈련).

## 1. 상황 설정과 대응 목표

**상황:** 인터넷에 열린 앱 서버의 컨테이너 하나가 침해됐다. 이 컨테이너는 몇 초마다 환경변수(DB 비밀번호, JWT 서명 키 등)를 외부 https 서버로 보낸다. 외부에서 "앱 서버에서 이상한 https 연결이 나간다"는 제보가 들어온다.

**재현 전에 확인한 약점**
- 앱 서버는 외부 https 가 필요 없다. 앱 이미지는 ssh 로 받고, 패키지는 Ubuntu 저장소(http)에서 받는다(`00-baseline-app1.txt`: apt 저장소가 모두 http, snap 없음).
- 그런데 Terraform ACL 이 web·data 두 서브넷 모두 외부 443 을 허용하고 있었다.
- 외부 통신을 보는 감시나 알림은 하나도 없었다.

| 목표 | 값 |
|---|---|
| 감지 | 사람의 제보 없이 2분 안에 알림 |
| 차단 | 앱 서버에서 외부 https(및 허용 목록 밖 모든 송신) 불가. 서비스·운영 경로(LB, SSH, apt, DNS, NTP)는 유지 |
| 시크릿 교체 | 유출이 의심되는 DB 비밀번호, JWT 서명 키를 서비스 중단 없이 교체. 사용자 영향을 수치로 확인 |
| 재발 방지 | 같은 설정 실수를 코드 검사(정책)와 커밋 전 검사로 막음 |

## 2. 재현 방법

```bash
tests/chaos/s4-exfil-mock.sh start            # app-1 에 모의 침해 컨테이너 (백엔드 이미지, 앱과 같은 Docker 네트워크)
tests/chaos/s4-exfil-mock.sh logs             # 5초마다 가짜 값을 203.0.113.10:443 으로 POST 한 기록
OUT=<폴더> tests/chaos/s4-exfil-mock.sh stop  # 증거(로그·설정, 가짜 값은 가림) 저장 후 제거
# 대응
CONFIRM=DB_PASSWORD config/deploy.sh rotate-secret DB_PASSWORD   # 무중단 (MySQL 이중 비밀번호)
CONFIRM=JWT_SECRET  config/deploy.sh rotate-secret JWT_SECRET    # 기존 로그인 모두 무효
config/deploy.sh egress-monitor                                  # 외부 통신 감시 (앱 서버)
terraform plan -out tfplan && terraform apply tfplan             # web 서브넷 송신 제한
```

시크릿 교체 동안 k6 부하(20 RPS, WebSocket 300개)를 걸어 영향을 쟀다.

## 3. 타임라인 (KST, 2026-12-05)

| 시각 | 본 것 | 한 것 |
|---|---|---|
| 14:14:44 | 앱 서버 호스트·컨테이너 모두 외부 https 응답 200 | 개선 전 상태 기록 |
| **14:15:16** | — | **모의 침해 시작** (5초마다 유출 시도) |
| 14:15~14:18 | 3분간 시도 21건(5초 간격 + 시도마다 4초 제한시간 대기라 약 9초에 1건), 모두 서버 밖으로 나감. **알림 0건**, 외부 통신 지표 없음 | 감지 수단 없음을 확인 |
| 14:18:35 | (가정) 외부 제보 접수 | 조사 시작 |
| 14:18:36 | tcpdump: 컨테이너 `172.18.0.3` → 호스트 NAT → `203.0.113.10:443` SYN 반복. 함께 보인 `10.10.1.47`·`.209` → `:8080` 은 LB 헬스체크(정상) | 외부로 가는 SYN 만 걸러 캡처 |
| 14:18:42 | `docker ps`: 배포한 적 없는 `gbchat-s4-mock`, 명령에 외부 POST 반복 | **원인 특정 (제보 후 7초)** |
| 14:19:04 | — | **격리**: 로그·설정 저장 후 컨테이너 제거 (제보 후 29초) |
| 14:19:44 | — | 외부 통신 감시 설치 (앱 2대) |
| 14:21:24 | — | **DB 비밀번호 교체** 시작 (부하 중) |
| 14:25:07 | HTTP 8,507건 중 실패 0. 옛 비밀번호 로그인 거부(1045) | 교체 완료 **222초** |
| 14:28:01 | — | **JWT 서명 키 교체** 시작 (부하 중) |
| 14:29:19 | 이후 테스트 끝까지 API 실패 55%, 노트북 포트 고갈 | 교체 완료 76초. 영향은 5절 |
| 14:34:06 | — | `terraform apply` 1: web ACL 에서 외부 443 허용 규칙 제거 (7초) |
| 14:34:36 | — | `UnexpectedEgress` 알림 규칙 배포 (promtool 검사 후 reload) |
| 14:35:07 | **외부 https 여전히 200.** ACL 에 넣은 적 없는 `1.1.1.1:853` 도 연결됨 | ACL 동작을 다시 확인 |
| 14:37 | **DKU CloudStack ACL 은 허용 목록 밖 송신을 기본으로 막지 않음**을 발견 | 끝에 '나머지 거부' 규칙을 넣는 새 plan, 정책 규칙 추가 |
| 15:06:18 | — | 새 plan 확인받은 뒤 `terraform apply` 2 (5초) |
| 15:06:32 | 외부 443·853 차단. LB·SSH 4대·apt(http)·DNS·NTP·VPC 내부 MySQL 정상 | 부작용 확인 |
| 15:07 | 첫 재측정은 차단 확인용으로 직접 보낸 연결이 먼저 알림을 울려 무효 처리 | 알림 해제를 기다려 다시 측정 |
| **15:10:16** | — | 개선 후 모의 침해 다시 시작 |
| 15:10:34 | **`UnexpectedEgress` 발생 (18초)**. Alertmanager → Discord 전송 실패 0 | 15:10:49 모의 제거 |
| 15:12:31 | — | 화면 수정 배포: 연결이 거부되면 토큰부터 확인 |
| 15:17:37 | — | JWT 서명 키 다시 교체 (수정 후 재측정) |
| 15:18:50 | 오류가 약 45초 만에 거의 0 으로 돌아옴 | 교체 61초 |
| 15:31:39 | data 서브넷도 허용 목록 밖 송신이 열려 있음(db-1·db-2 → `1.1.1.1:853` 연결됨) | 같은 규칙의 plan 확인받은 뒤 `terraform apply` 3 (4초) |
| 15:31:57 | db 서버 외부 853·22 차단. 443·80·DNS·NTP, MySQL·Redis 복제, SSH, Prometheus 수집 11/11 정상 | 부작용 확인 |
| 15:35:15 | healthchecks.io 생존 신호 2분 30초 동안 3회 전송, 실패 0 | 알림 경로 유지 확인 |
| 15:40:39 | 테스트 알림 `S4ConnectivityTest` 가 Discord 에 도착(사용자 확인), 전송 실패 0 | data 송신 제한 뒤 Discord 경로 확인 |
| 12-06 14:31:08 | (외부 검토 반영 뒤) app-1 → VPC 밖 10.x(VPN 서버 22번) 시도, ACL 차단 | 감시 허용 목록을 VPC 대역으로 좁힌 효과 시험 |
| 12-06 14:31:26 | `UnexpectedEgress` 발생 (18초). 좁히기 전에는 알림 없이 지나갔을 시도 | — |
| 12-06 14:31:13 | — | app-2 에서 감시 연결 규칙(OUTPUT)을 일부러 뗌 |
| 12-06 14:36:28 | `EgressMonitorBroken` 발생 (5분 15초) | 14:36:29 감시 다시 설치. **너무 빨리 되돌려** 묶음 대기(30초) 전에 해제 → Discord 에 아무것도 안 감 |
| 12-06 14:40 | 사용자: Discord 에 온 것은 `UnexpectedEgress` 뿐. 알림 기록을 보니 12-05 15:06 이후 **`UnexpectedEgress` 36회**(앱 2대), 시험은 3회뿐 | 커널 로그 목적지와 같은 시각의 서비스 실행을 대조 |
| 12-06 14:45 | 나머지 33회는 Ubuntu 기능이 외부 443 으로 가다 ACL 에 막힌 것: fwupd-refresh(Fastly), motd-news(AWS), 로그인 때 새 릴리스 확인(Canonical) | 앱 서버에서 이 기능들을 끔(`config/security/quiet-os.sh`) |
| 12-06 14:48 | 그 경로를 일부러 다시 실행(motd 스크립트, apt update, 막은 서비스 시작) → 외부 접속 시도 0건, apt(http) 정상 | — |
| 12-06 14:49:32 | — | `EgressMonitorBroken` 재시험: app-2 연결 규칙 제거, 이번에는 Discord 전송까지 기다림 |
| 12-06 14:55:23 | 발생 14:54:50(5분 18초), **Alertmanager → Discord 전송 14:55:23 (5분 51초)**, 사용자가 Discord 도착 확인 | 14:55:30 복구 |
| 12-07 15:20 | 하루 관찰 집계(12-06 14:47 이후 약 24.5시간): 두 앱 서버 차단 카운터 0 유지, **`UnexpectedEgress` 0회**, `EgressMonitorBroken` 은 14:55 재시험 1회뿐, 감시 연결 끊김 없음 | 오탐 수치 확정 (`2026-12-07/s4-24h-egress.txt`) |

## 4. 조치와 설계 변경

### 4.1 Terraform 변경 (`terraform/network.tf`)

```diff
   common_egress = [
     { n = 100, proto = "all", port = null, cidrs = [var.vpc_cidr], desc = "to other tiers in VPC" },
     { n = 110, proto = "tcp", port = "80", cidrs = ["0.0.0.0/0"], desc = "package download (http)" },
-    { n = 111, proto = "tcp", port = "443", cidrs = ["0.0.0.0/0"], desc = "package/image download (https)" },
     { n = 120, proto = "udp", port = "53", cidrs = ["0.0.0.0/0"], desc = "dns" },
     { n = 121, proto = "udp", port = "123", cidrs = ["0.0.0.0/0"], desc = "ntp" },
   ]
+  # 외부 https 는 data 서브넷만 (Alertmanager → Discord·healthchecks.io, 모니터링 이미지)
+  data_https_egress = [
+    { n = 111, proto = "tcp", port = "443", cidrs = ["0.0.0.0/0"], desc = "package/image download (https)" },
+  ]
+  # DKU CloudStack ACL 은 허용 규칙에 없는 송신을 기본으로 막지 않는다 → 두 서브넷 모두 끝에 '나머지 거부'를 명시
+  egress_deny_all = [
+    { n = 900, proto = "all", port = null, cidrs = ["0.0.0.0/0"], desc = "deny all other egress (no implicit deny)", action = "deny" },
+  ]
 ...
-      action       = "allow"
+      action       = try(rule.value.action, "allow")
```

plan 결과는 세 번 모두 `0 to add, 1 to change, 0 to destroy`(ACL 규칙만 바뀜, VM 재생성 없음). 1·2차는 web, 3차는 data ACL.

| 서브넷 | 외부로 허용하는 송신 (나머지 거부) |
|---|---|
| web (앱 서버) | VPC 내부, http 80, DNS 53/udp, NTP 123/udp |
| data (DB·모니터링) | 위 + https 443 (Discord·healthchecks.io·이미지 받기) |

### 4.2 정책(Conftest, `terraform/policy/terraform.rego`)

| 규칙 | 막는 것 | 테스트 |
|---|---|---|
| `[앱 서버 외부 https 금지]` | web 서브넷 egress 허용 규칙이 외부(사설 대역 밖)로 443 을 여는 것(tcp 443, 또는 protocol all) | `test_web_https_egress_denied`, `test_web_all_protocol_egress_to_world_denied` |
| `[송신 기본 거부 누락]` | 모든 서브넷 ACL 에 `action=deny, protocol=all, 0.0.0.0/0` egress 규칙이 없는 것 | `test_web_without_egress_deny_all_denied`, `test_data_without_egress_deny_all_denied` |

`conftest verify` 14개 통과, 실제 plan JSON 에도 적용해 통과.

### 4.3 감지: 외부 통신 감시 (`config/security/`)

- iptables `GBCHAT_EGRESS` 체인을 OUTPUT(호스트)과 DOCKER-USER(컨테이너)의 새 연결에 건다.
- 허용 목록: VPC 대역(10.10.0.0/16, ACL 과 같음), Docker 브리지, DNS 53, NTP 123, http 80. 그 밖은 커널 로그(`GBCHAT-EGRESS`, 분당 6건까지)에 남기고 센다.
  - 처음에는 사설 대역(10.0.0.0/8) 전체를 허용했다. DKU 에서는 다른 VPC·VPN 서버도 10.x 라, ACL 이 막는 시도가 알림 없이 지나갔다(12-06 외부 검토에서 지적 → VPC 대역으로 좁힘).
- systemd 타이머가 30초마다 카운터를 node-exporter textfile 지표 `gbchat_egress_unexpected_total` 로 쓴다.
- Prometheus 알림 `UnexpectedEgress`: `increase(...[2m]) > 0`(`for` 없음, 1건이라도 바로).
- **감시 자체가 꺼진 경우**도 본다(`EgressMonitorBroken`, 5분). 누가 iptables 를 초기화하면 카운터는 0 에 머물러 아무 알림도 없게 된다. S1 에서 배운 "값이 아니라 없어진 것을 보는 알림"과 같은 원칙으로, ① 연결 규칙이 떨어짐(`gbchat_egress_monitor_hooked == 0`) ② 지표 파일이 2분 넘게 갱신되지 않음 ③ 앱 서버인데 지표가 없음 중 하나면 울린다.
- 막는 일은 ACL 이 한다. 가상 라우터에서 막히므로 시도는 서버에서 보인다.
- 앱 서버에서는 Ubuntu 가 스스로 외부 https 로 접속하는 기능(motd-news, fwupd-refresh, 새 릴리스 확인, apt news·ESM 캐시)을 끈다(`quiet-os.sh`). 차단된 뒤에도 이 기능들이 계속 시도해 하루 33회 오탐을 냈다. 보안 업데이트는 http 저장소를 쓰므로 영향 없음.
- `deploy.sh app` 이 앱을 배포할 때마다 함께 설치한다. cloud-init 에 넣지 않은 것은 user-data 를 바꾸면 VM 이 다시 만들어지기 때문이다.

### 4.4 대응: 시크릿 교체 (`config/deploy.sh rotate-secret`)

| 시크릿 | 방법 | 사용자 영향 |
|---|---|---|
| `DB_PASSWORD` | MySQL 8.4 이중 비밀번호: `ALTER USER … RETAIN CURRENT PASSWORD` → 앱을 한 대씩 새 값으로 재시작 → `DISCARD OLD PASSWORD`. db-1 의 `.env` 도 갱신 | 없음(실패 0) |
| `JWT_SECRET` | 새 값으로 앱을 한 대씩 재시작. 바뀌는 순간 기존 토큰이 모두 무효 = 유출된 토큰도 무효 | 모든 사용자가 다시 로그인 |

- 새 값은 `.env.prod` 에서 환경변수로만 다루고 출력하지 않는다.
- 교체 전 파일은 `.env.prod.bak-*`(gitignore)으로 남기고, 교체를 확인한 뒤 지웠다.
- `CONFIRM=<키>` 가 없으면 실행하지 않는다.
- 지난 DB 비밀번호 교체가 중간에 멈춰 보조 비밀번호가 남아 있으면 실행하지 않는다. 그대로 다시 하면 `RETAIN` 이 보조 비밀번호(아직 일부 앱이 쓰는 원래 값)를 지난번 새 값으로 바꿔, 새 값을 받지 못한 앱 서버가 DB 접속을 잃는다. 복구 절차는 런북 5절.
- **유출을 가정한 시크릿 4개 중 3개를 교체했다.** 앱 서버 환경변수에는 `DB_USERNAME`, `DB_PASSWORD`, `REDIS_PASSWORD`, `JWT_SECRET` 이 있다. `DB_USERNAME` 은 비밀이 아니고, **`REDIS_PASSWORD` 는 교체하지 않았다.** Redis 는 web 서브넷에서만 접근되고(ACL), 바꾸려면 Redis 2대·Sentinel 3개의 설정과 복제 인증을 함께 바꿔야 해서 이번 범위에서 뺐다(남은 위험).

### 4.5 앱 수정: 무효 토큰으로 끝없이 재연결하지 않기

- 처음 JWT 를 교체했을 때 화면(`stomp.js`)은 서버의 연결 거부(STOMP ERROR)를 받고도 옛 토큰으로 계속 재연결했다.
- 서버 문구("Failed to send message…")로는 토큰 무효와 DB 오류를 구분할 수 없어, ERROR 를 받았다고 바로 로그아웃시키면 DB 장애 때 모두 로그아웃된다.
- 그래서 연결 전에 ERROR 를 받으면 화면이 `GET /api/v1/auth/me` 로 토큰을 확인한다. 401 이면 기존 규칙대로 로그아웃하고 로그인 화면으로 보낸다.
- k6 도 브라우저와 같게 바꿨다: 재연결 간격 1, 2, 4, 8, 10초, 거부당하면 토큰을 확인하고 다시 로그인, VU 하나 = 사용자 한 명.

### 4.6 재발 방지: 커밋 전 시크릿 검사 (`.githooks/pre-commit`)

- CI 의 gitleaks 는 push 된 뒤에야 잡아서, 그때는 이미 원격 이력에 남는다.
- pre-commit 훅이 스테이징한 내용을 gitleaks(v8.28.0, 로컬 또는 Docker)로 검사해 커밋 자체를 막는다. 켜기: `git config core.hooksPath .githooks`.
- 검사 도구가 없으면 커밋을 막는다(검사 없이 통과하지 않게).
- 확인: 임시 저장소에서 깨끗한 커밋은 통과했고, 가짜 AWS 형식 키를 넣은 커밋은 `leaks found: 1` 로 막혔다(약 6초, 첫 실행은 이미지 받기 포함). 운영 저장소에는 가짜 키도 넣지 않았다.
- **기본 규칙의 빈틈 (12-06 외부 검토에서 지적, 시험으로 확인):** gitleaks 기본 규칙은 이 서비스에서 사용자가 직접 넣는 두 값, Discord 웹훅 URL 과 healthchecks.io 핑 URL 을 잡지 못했다(가짜 URL 파일 → `no leaks found`). 자동 생성되는 DB 비밀번호·JWT 키는 일반 규칙에 잡힌다. CI 의 gitleaks 도 같은 규칙이라 push 뒤에도 못 잡는 상태였다.
  - `.gitleaks.toml` 에 두 형식을 사용자 정의 규칙으로 추가했다(기본 규칙은 유지). gitleaks 가 검사 폴더의 이 파일을 자동으로 읽으므로 CI 와 훅이 같은 규칙을 쓴다.
  - 시험: 가짜 Discord·healthchecks URL 을 각각 커밋 → 훅이 둘 다 `leaks found: 1` 로 막음. 운영 `.env.prod`(gitignore)에서도 두 값이 새 규칙으로 잡힘. 새 규칙으로 저장소 이력 전체를 다시 검사 → 0건(과거에 커밋된 적 없음).
- 훅은 클론마다 켜야 한다(`core.hooksPath`). 이 작업 PC 의 클론은 12-06 에 켰다. 다른 클론에서는 CI 가 마지막 방어선이다.

## 5. 대응 전후 수치

| 지표 | 전 | 후 | 근거 |
|---|---|---|---|
| 외부 통신 감지 | **없음** (3분간 21건, 알림 0) | **18초** 만에 `UnexpectedEgress`. Discord 도착은 직접 재지 않음. 묶음 대기 30초를 더해 계산상 약 48초 | `02-before-detection.txt`, `12-alert-timing.txt` |
| 앱 서버 → 외부 443 | 연결됨 (https 200) | 차단 (시간 초과) | `01-before-https.txt`, `11-after-deny.txt` |
| 앱 서버 → 허용 목록 밖 기타 포트(853 등) | 연결됨 | 차단 | 같은 곳 |
| DB 서버 → 허용 목록 밖 포트(853, 22) | 연결됨 | 차단 (443 은 알림용으로 허용 유지) | `15-data-before.txt`, `16-data-apply.txt` |
| 운영 경로 (LB, SSH, apt, DNS, NTP, VPC 내부, 복제, 수집, 알림) | 정상 | 정상 | `11-after-deny.txt`, `16-data-apply.txt` |
| 원인 특정 / 격리 (제보부터) | — | 7초 / 29초 | 타임라인 |
| DB 비밀번호 교체 | 수단 없음 | **222초, HTTP 실패 0/8,507**. WebSocket 450회 끊김 → 모두 재연결(p95 4.4초) | `k6-db.txt` |
| JWT 교체 뒤 API 오류 | 테스트 끝까지 계속 (55%, 401 1,168 + 포트 고갈 2,792) | 약 45초 뒤 거의 0. 전체 3.1%(401 147, 시간 초과 75) | `k6-jwt.txt`, `k6-jwt2.txt` |
| JWT 교체 뒤 WebSocket 재접속 | 6분간 63,226회 (초당 169회) | 1,107회. 다시 로그인 444건, 재연결 p95 35초 | 같은 곳 |
| VPC 밖 10.x 로의 시도 | 알림 없음(감시가 10.0.0.0/8 전체를 허용) | 18초 | `18-monitor-tests.txt` |
| 감시가 꺼짐(연결 규칙 제거) | 알림 없음, 카운터 0 에 머묾 | Discord 전송까지 5분 51초 (`EgressMonitorBroken`) | `20-monitor-broken-retest.txt` |
| `UnexpectedEgress` 오탐 | 약 23시간에 33회 (OS 기능이 막힌 443 시도) | **약 24.5시간에 0회** (OS 기능 끔, 재실행 시험 0건, 감시 연결 유지) | `19-quiet-os-verify.txt`, `2026-12-07/s4-24h-egress.txt` |
| 같은 설정 실수 | 코드 검사 없음 | 정책 2개가 plan 에서 막음 (송신 거부 누락은 모든 서브넷) | `conftest verify` |
| 시크릿 커밋 | push 뒤 CI 에서 발견. Discord·healthchecks URL 은 CI 도 못 잡음 | 커밋 단계에서 차단(훅을 켠 클론), 두 URL 도 CI·훅 모두 잡음 | 임시 저장소 시험 (`.gitleaks.toml`) |

**측정의 한계**
- 개선 전 JWT 교체에서 나온 '응답 없음' 2,792건은 서버가 아니라 노트북의 Windows 임시 포트가 고갈된 것이다(`Only one usage of each socket address`). 원인은 k6 가 1초마다 재접속하던 방식이었다. 실제 브라우저는 백오프가 있어 이만큼 몰리지는 않는다. 다만 화면도 무효 토큰으로 계속 재시도했다는 결함은 실제였다.
- 감지 측정 때 Discord 도착 시각은 직접 재지 않았다(Alertmanager 전송 성공 카운터와 `group_wait: 30s` 로 추정). 사용자는 그 알림의 '복구됨'(15:17)을 받았고, data 송신 제한 뒤에는 테스트 알림의 '발생' 메시지 도착을 확인했다.
- 유출 목적지가 예약 주소라 개선 전에도 응답은 오지 않는다. "유출 성공 여부"는 같은 경로의 일반 https 요청(시크릿 없음)이 200 이었는지로 판정했다.

## 6. 포스트모템

**요약:** 모의 침해는 사람의 제보가 있어야 알 수 있었고, 앱 서버에서 외부로 나가는 길이 모두 열려 있었다. 대응 중 "ACL 이 허용 목록 밖을 막아 준다"는 설계 가정이 틀렸다는 것을 알게 됐다. 지금은 두 서브넷 모두 허용 목록 밖 송신이 막혀 있고(앱 서버는 외부 https 도 불가), 앱 서버에서 시도하면 18초 안에 알림이 온다.

**근본 원인**
1. **확인하지 않은 가정.** "ACL 에 허용 규칙을 쓰면 나머지는 막힌다"고 보고 설계했다. DKU CloudStack 에서는 송신에 기본 거부가 없었다. 배포 뒤 허용 목록 밖으로 나가 보는 시험을 한 번도 하지 않았다. 443 허용 규칙을 지운 첫 apply 는 실제로는 아무 효과가 없었다.
2. **필요 이상으로 열어 둔 송신.** 두 서브넷에 공통 송신 규칙을 쓰면서, 앱 서버에는 필요 없는 외부 https 까지 열었다.
3. **"나가는 것"을 보는 감시가 없었다.** 감시는 들어오는 요청과 서버 상태만 봤다.
4. **교체 절차가 없었다.** 시크릿이 첫 배포 때 무작위로 만들어진 뒤 바꾸는 방법이 정해져 있지 않았다.
5. **토큰 무효를 고려하지 않은 클라이언트.** 화면은 연결 거부를 일시적 오류로만 다뤘다. 401 로 강제 로그아웃될 때 상단 메뉴가 로그인 상태로 남는 버그도 있었다(원래 있던 버그지만 JWT 교체 때 모든 사용자가 보게 됨 → `route()` 가 화면을 바꿀 때마다 메뉴를 다시 그리게 수정).
6. **검사 도구를 시험하지 않고 믿음.** gitleaks 를 "시크릿 검사"로 두고, 이 서비스의 시크릿 형식을 실제로 잡는지는 시험하지 않았다. 감시도 처음에는 "감시 자체가 꺼지는" 경우를 보지 않았다.
7. **알림 피로를 설계에서 보지 않음.** `UnexpectedEgress` 를 "1건이라도 바로" 울리게 하면서, 차단 뒤 OS 가 스스로 시도하는 접속이 있는지 하루 운영해 보지 않았다. 실제로 약 23시간에 33회 오탐이 났고, 시험 중 본 오탐도 "확인용 연결"로만 해석하고 넘어갔다. 진짜 유출 알림이 소음에 묻힐 수 있는 상태였다. 차단(ACL)과 감시(알림)를 함께 넣을 때는 '평소 막히는 것'부터 없애야 한다.

**잘한 점**
- 개선 후 확인 단계에서 "차단됐을 것"을 믿지 않고 실제로 연결해 봐서 첫 apply 가 효과 없음을 바로 찾았다.
- ACL 변경마다 plan 을 보여 주고 확인받은 뒤 apply 했고, 직후 서비스·운영 경로를 모두 시험했다.
- DB 비밀번호는 이중 비밀번호로 부하 중 실패 0 으로 교체했다.

**남은 위험과 개선**

| 항목 | 내용 | 미룬 이유 |
|---|---|---|
| data 서브넷 443 | 알림 때문에 외부 https 를 열어 두어, DB 서버가 침해되면 https 로 나갈 수 있음. 외부 통신 감시도 앱 서버에만 설치 | 목적지를 Discord·healthchecks 로만 좁히려면 IP 가 바뀌는 서비스라 프록시가 필요 |
| http 80 송신 | apt 를 위해 외부 80 이 열려 있어, 평문 http 로는 여전히 나갈 수 있음(감시에서도 허용 목록) | 저장소 주소만 허용하려면 프록시나 내부 미러가 필요. 예산(4 vCPU) 밖 |
| DNS 터널링 | 53 으로 데이터를 빼내는 방법은 막지 않음 | 내부 DNS 해석기와 질의 기록이 필요 |
| JWT 교체 뒤 로그인 폭주 | 다시 로그인 444건이 몰려 앱 CPU 100%, API p95 약 3초 (`14-cpu-jwt2.txt`) | 키를 두 개 받는 검증(새 키로 서명, 옛 키도 일정 시간 인정)이나 토큰 블랙리스트가 필요. 앱 구조 변경 |
| JWT 교체 중 30초 | 한 대씩 바꾸는 동안 두 서버의 서명 키가 다름 | 위와 같은 이중 키 검증으로 해결 |
| Redis 비밀번호 미교체 | 유출 가정 시크릿 4개 중 유일하게 교체하지 않음. 교체 절차도 없음. Redis 는 web 서브넷에서만 접근되므로 영향은 제한적 | Redis 2대·Sentinel 3개 설정과 복제 인증을 함께 바꿔야 함 |
| 감시 지표 0 기록 | 한 번 카운터가 0 으로 기록된 원인을 확정하지 못함. 읽기에 실패하면 덮어쓰지 않게 고쳤고, 개선 후 측정에서 알림이 정상 동작함 | 재현되지 않음 |
