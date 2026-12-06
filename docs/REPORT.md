# GroupBuy Chat 인프라 설계·구축 리포트

> **뼈대 (2026-12-06 작성).** 장마다 들어갈 내용, 근거 파일, 이미 측정한 수치, 아직 없는 것을 적어 두었다.
> 표시: ✅ 자료 있음 · ⏳ 12-07 전체 재생성 뒤 채움 · ❌ 아직 없음(만들어야 함). 본문은 이 뼈대를 따라 채운다.
> 분량 목표: 본문 약 20쪽(안내서 권장 10~30쪽, 캡처·부록 제외). 쪽수는 장 제목 옆 괄호.
> 배점 표기: ①~⑧ 은 안내서 6장 평가 항목, 괄호 안은 세부 배점.

- 학번·이름: (제출 직전 기입)
- 저장소: https://github.com/Bsbd0205/groupbuy-chat (공개 전환 예정, 공개 시 +2점)
- 클라우드: DKU Solid Cloud (Apache CloudStack), Terraform `cloudstack/cloudstack` 0.7.0(패치)

---

## 0. 요약 (1쪽) ❌

한 쪽 안에 결과만: 서비스 한 줄, 우선순위(가용성 1 / 성능 2), 구성(VM 4대, 할당량 100%), 핵심 수치 6개, 시나리오 2개 결과, 남은 위험 3개.

| 수치 | 값 | 근거 |
|---|---|---|
| 처리량 | 145 RPS 까지 오류 0 (설계 목표 20 RPS 의 7배), 서버 p95 31~33ms | `evidence/load-test-2026-12-04.md` |
| 병목 개선 | 조회 p95 553ms → 65ms (목록 N+1·페이지·인덱스) | 같은 파일 |
| 앱 서버 장애 | 재연결 4.3초, HTTP 9,701건 중 실패 1 | `evidence/failover-2026-12-05.md` E1 |
| MySQL 장애 | 복구 약 92초, 잃은 쓰기 1건 | S1, E4b |
| 시점 복구 | 약 7분, 잃은 데이터 0 | `evidence/backup-pitr-2026-12-05.md` |
| 비정상 외부 통신 감지 | 없음 → 18초 | S4 |
| 전체 재생성 + 백업 복원 RTO | ⏳ | `evidence/recreate-2026-12-07.md` |

---

## 1. 기획·요구사항 (2쪽) — ① 8점 ✅

근거: `docs/REQUIREMENTS.md` (거의 그대로 옮기고 줄임)

### 1.1 문제와 사용자 (2)
- 동네 공동구매: 글로 모집하고 채팅으로 조율. 고객은 일반 사용자(지역 주민), 대상 지역 용인 수지구.
- 원본: 팀 프로젝트(AIBE3 Team5)에서 본인 담당 기능(채팅·공동구매)을 가져와 단독 서비스로 구성. 출처 `README.md`, `THIRD_PARTY.md`.

### 1.2 우선순위와 수치 목표 (3)
- 1순위 가용성, 2순위 성능·확장, 보안 기본 수준, 비용은 고정 조건(할당량). 트레이드오프 한 단락(REQUIREMENTS 2장).
- SLO 표: 가용성 99.5%/30일, 조회 p95 ≤ 300ms, 쓰기 p95 ≤ 500ms, 채팅 전달 p95 ≤ 500ms, 오류율 < 0.5%.
- "99.9% 가 아닌 이유", "99.0% 가 아닌 이유" (MySQL 수동 전환 + 새벽 대응 인력).
- RTO·RPO 표 (REQUIREMENTS 5장).

### 1.3 규모 가정과 산정 근거 (3)
- 가입 5,000 / DAU 1,000 / 1인 30 요청 → 피크 약 10 RPS, 설계 목표 20 RPS(N+1), 연결 300, 메시지 3/초, 데이터 연 2GB.
- 가정과 계산을 구분해서 표시(이미 표에 있음). 근거가 가장 약한 가입자 수는 10배 시험으로 민감도 확인.

---

## 2. 인프라 설계 (5쪽) — ② 20점

### 2.1 전체 구성도 ❌ (그림 필요)
- 그림 1: VPC(10.10.0.0/16) — web 서브넷(app-1, app-2), data 서브넷(db-1, db-2), LB, VPN 경로, 관리용 포트 포워딩, ACL 경계, 외부(Discord·healthchecks.io).
- 서버별 역할 표: app(백엔드·프론트, Sentinel 1개는 app-1), db-1(MySQL 주·Redis 주), db-2(MySQL 복제·Redis 복제·Prometheus·Grafana·Alertmanager·백업·**업로드 공유 NFS**).
- 작성 방법: Mermaid 로 그려 PDF 변환 때 이미지로(8장 참고). **재생성(12-07) 뒤 구성으로 그린다** (관리 포트 8081, NFS 반영).

### 2.2 워크플로우 도식 ❌ (그림 3개, 안내서 필수)
- 그림 2 요청 처리 흐름: 브라우저 → LB(80) → app(8080) → Redis(캐시·Pub/Sub, Sentinel) / MySQL(주) / NFS(이미지). WebSocket(STOMP) 과 다른 서버 사용자에게 Redis Pub/Sub 로 전달.
- 그림 3 배포 흐름: git push → CI(fmt·validate·tflint·trivy·conftest verify·gitleaks·백엔드 테스트) → 노트북에서 plan → 사람 확인 → apply → `deploy.sh`(이미지 빌드·전달, 한 대씩 교체, 준비 확인).
- 그림 4 시나리오 대응 흐름: 지표 → Prometheus 규칙 → Alertmanager → Discord / 생존 신호 → healthchecks.io → 런북 → 조치 → 확인 → 포스트모템.

### 2.3 이중화와 SPOF 제거 (5) ✅
- 앱 2대 + LB(leastconn), Redis Sentinel 3표(quorum 2), MySQL GTID 복제 + 수동 승격 도구, 백업(매일)·binlog.
- **SPOF 표**: 구성요소별 "죽으면 / 대책 / 측정값 / 남는 위험". 남는 SPOF: LB(가상 라우터, DKU 제공), db-2 에 모은 모니터링·백업·이미지 공유, MySQL 승격은 사람.
- 근거: `evidence/failover-2026-12-05.md`, S1.

### 2.4 부하 분산·확장·캐시 (5) ✅
- LB leastconn 과 WebSocket 쏠림 관찰(앱 2대 분배 100:0 → 부하가 커지면 나뉨), 결정과 근거(`load-test` 5장).
- 캐시: Redis(방마다 최근 메시지 100개, 방 참여자 집합), Pub/Sub 로 서버 간 채팅 전달. 캐시 히트율 수치 ❌ (Redis `keyspace_hits/misses` 로 뽑을 수 있는지 확인, 없으면 "측정 안 함"으로 정직하게).
- 수평 확장: 앱은 상태 없음(세션 JWT, 이미지 NFS) → 대수만 늘리면 됨. 확장 시 바뀌는 것은 7장.

### 2.5 네트워크와 접근 경로 분리 (3) ✅
- 서브넷 2개 + ACL 표(인바운드·송신, 규칙 번호별). 관리 접근: VPN → 포트 포워딩 → app-1 → 내부(점프). DB 는 web 서브넷에서만.
- 송신 제한: web 은 외부 https 금지, 두 서브넷 모두 900 deny-all (DKU ACL 은 송신 기본 거부가 없음을 S4 에서 발견).
- 관리 포트 8081 분리(LB 로 지표·swagger 안 보임) ⏳.

### 2.6 대안 비교와 트레이드오프 (3) ✅
- VM 4대 배분(앱 3대 vs 앱 2 + 복제 1): 처리량 대신 가용성(REQUIREMENTS 2장).
- MySQL 자동 전환(Orchestrator 등) vs 수동 승격: 할당량·복잡도·split-brain 위험 → 수동 + 알림 + 런북.
- 쿠버네티스 vs VM+compose: 할당량 4 vCPU 에서 컨트롤 플레인 비용.
- 이미지 저장: NFS(db-2) vs DB BLOB vs 객체 저장소 (`docs/RUNBOOK-full-rebuild.md` 발견한 문제).
- leastconn 유지 결정.

---

## 3. Terraform 구축과 재현 (3쪽) — ③ 12점, ⑤ 일부

### 3.1 서비스 동작 (4) ✅/⏳
- 화면 캡처 ❌ (목록, 상세, 채팅 두 사용자, 이미지): 재생성 뒤 찍는다. 스모크·UI 테스트 결과(`tests/e2e-smoke.mjs`, Playwright).

### 3.2 Terraform 구성 (5 중 일부) ✅
- 파일 구성: `network.tf`(VPC·서브넷·ACL), `compute.tf`(VM 4대, Custom 오퍼링), `loadbalancer.tf`(LB·포트 포워딩), `variables.tf`, `outputs.tf`, `templates/cloud-init.yaml.tftpl`, `terraform.tfvars.example`.
- Provider 가 지원하지 않거나 DKU 에서 막힌 것: provider 패치(`terraform/provider-patch/`, 수정 고지), MTU 1450(cloud-init 으로).
- 서버 설정은 Terraform 이 아니라 `config/deploy.sh`(자원이 아닌 소프트웨어 배포) — 안내서 "자원은 Terraform" 과의 경계 설명.

### 3.3 destroy 후 재생성 (5 중 나머지) ⏳
- 12-03: 빈 상태 → 서비스 656초(`evidence/recreate-2026-12-03.md`).
- **12-07: 최종 코드로 다시 + 백업에서 데이터 복원** — 단계별 시간, RTO, EXPECT 체크섬 일치, 이미지 6개 200 (`docs/RUNBOOK-full-rebuild.md`) ⏳.
- plan·apply 출력 캡처 ❌ (재생성 때 찍는다, 공인 IP 가림).

### 3.4 fmt·validate·변수 분리 (3) ✅
- CI 기록 캡처 ❌ (GitHub Actions 화면 1장).

---

## 4. 검증과 수치 (4쪽) — ④ 15점

### 4.1 부하 테스트와 병목 분석 (5) ✅
- 부하 생성 경로의 한계 먼저 측정(LB 가 요청마다 연결을 닫음, Docker k6 한계 → PC 직접 실행) `evidence/load-baseline-2026-12-04.md`.
- 개선 전 → 원인 2개(목록 N+1·페이지 없음·인덱스 없음 / 조용한 WebSocket 50초 끊김) → 개선 → 전후 표 → 용량 한계(145 RPS).
- k6 결과 캡처 ❌ (터미널 요약 1장, 결과 폴더에 txt 있음).

### 4.2 장애 주입과 페일오버 (4) ✅
- E1~E4b 요약 표(위 0장 수치), 각 1~2줄 + 고친 것(E2 heart-beat, E3 재동기화).

### 4.3 SLI·SLO 달성 여부 (3) ✅
- SLO 표에 "측정값 / 달성" 열. 가용성 99.5% 는 30일 측정이 없으므로 "장애 시험에서의 중단 시간으로 예산 계산"으로 정직하게.

### 4.4 백업·복구와 RPO·RTO (3) ✅/⏳
- 시점 복구 7분·손실 0, 옛 주 서버 재구성 64초, **전체 재생성 + 복원 RTO** ⏳.
- 백업이 같은 VPC 안에만 있다는 위험 → 노트북 사본 절차.

---

## 5. 보안과 DevSecOps (3쪽) — ⑤ 10점

### 5.1 접근 제어·최소 권한·네트워크 분리 (3) ✅
- ACL 표(2.5 참조), SSH 키만·비밀번호 로그인 끔·fail2ban(cloud-init), DB 계정 분리(앱·복제·지표 수집 읽기 전용), 컨테이너 비root(UID 999), 관리 포트 분리 ⏳.

### 5.2 정적 분석과 조치 (3) ✅
- 근거: `evidence/static-analysis/` (원본 출력 + README). 범용 스캐너가 CloudStack 을 검사하지 않는다는 점 → 직접 정책.
- 조치 표, 미조치 2건과 사유. 최종 실행 ⏳ (`final/`).
- 캡처 ❌: conftest 결과 터미널 1장.

### 5.3 Policy as Code·파이프라인 (2) ✅
- 정책 규칙 표(SSH, DB 외부 노출, 외부 https, 송신 기본 거부, 관리 포트, 예산, 키·expunge, 태그), 테스트 16개(일부러 어긴 입력).
- CI 단계 표(`.github/workflows/ci.yml`).

### 5.4 시크릿 관리와 라이선스 (2) ✅
- `.env.prod`(gitignore), 키는 환경변수, gitleaks(CI 이력 전체 + pre-commit + 웹훅·hc-ping 규칙), 시크릿 교체 도구(S4).
- `THIRD_PARTY.md`, provider 수정 고지(Apache-2.0 4(b)).

---

## 6. 시나리오 대응 (5쪽) — ⑧ 20점

각 시나리오: 상황·목표(4) / 타임라인·로그·캡처(6) / 개선 설계·전후 수치(6) / 포스트모템(4). 본문은 요약, 전체는 `scenarios/` 로 링크.

### 6.1 S1 장애: 새벽 MySQL 주 서버 정지 ✅
- 목표 15분 → 실측 약 92초, 잃은 쓰기 1건. 복제 서버 없음 10시간 무알림 → `MySQLNoReplica` 5분 52초(실제 재현).
- 캡처: `evidence/grafana/s1-*.png` (4장) + Discord 알림 ❌.

### 6.2 S4 보안 사고: 비정상 외부 통신·시크릿 유출 의심 ✅/⏳
- 감지 없음 → 18초, web 외부 https 차단·deny-all, DB 비밀번호 무중단 교체(8,507건 중 실패 0), JWT 교체, gitleaks 규칙.
- OS 기능 오탐: 약 23시간 33회 → **N회 (12-07 집계)** ⏳.
- 캡처: `evidence/grafana/s4-*.png` (3장) + Discord 알림 ❌.

---

## 7. 비용과 상용화 (2쪽) — ⑦ 7점 ✅

근거: `docs/COST.md` (단가 "확인 필요" 표시를 공식 가격표로 확인 ❌)
- 문제 선택과 차별점(2): 동네 단위 + 실시간 채팅, 마감 직전 몰림 → 가용성·성능 우선.
- 비용 구조(3): 지금 0원(할당량 100%), AWS 로 옮기면 월 약 $158(NAT 포함), DAU 1인당 약 220원.
- 규모가 커질 때(2): 10배까지 VM 그대로, 먼저 부딪히는 것(DB 디스크 1년, WebSocket 3,000 연결 미측정), 숨은 비용(NAT·CPU 크레딧·VPN).

---

## 8. AI 활용 (2쪽) — ⑥ 8점 ✅

근거: `ai-log.md`, `CLAUDE.md`
- 범위와 방법(2): Claude Code, 지침 파일(CLAUDE.md), 통과 조건(fmt·validate·conftest·shellcheck·promtool·CI), 위험한 작업은 사람 승인(apply·push·DB 변경).
- 확인 방법(3): 실측으로 확인(체크섬, 부하, 실제 장애), 사용자가 붙여 준 외부 검토 의견을 코드로 다시 확인해 반영(그대로 따르지 않은 사례 포함).
- 틀린 사례 분석(3): ai-log 의 43건 중 대표 4~5건 골라 "무엇을 / 왜 틀렸나 / 어떻게 찾았나" — 후보: #40·#42(옛 이미지 조합 미점검), #43(업로드 공유 누락), S4 감지 측정 오염, 확인 전 "사용자 수신"이라고 쓴 것.

---

## 9. 회고와 남은 위험 (1쪽) ❌

- 남은 위험 표(현재 목록, 최종 정리 필요): MySQL 수동 승격, db-2 에 모은 역할(모니터링·백업·이미지), 백업이 같은 VPC, data 서브넷 443 과 http 80 송신 허용·DNS 터널링, JWT 이중 키 없음(교체 때 재로그인 몰림 CPU 97%), REDIS_PASSWORD 미교체, WebSocket 3,000 연결 미측정, LB 분배 쏠림.
- 배운 것 3가지.

---

## 부록

- A. 저장소 구조와 실행 방법 (README 로 연결)
- B. 증거 목록: `evidence/` 파일별 한 줄
- C. 캡처 (본문 쪽수 밖)

## 작성 순서와 남은 일

| 할 일 | 언제 | 상태 |
|---|---|---|
| 1·4·5·7·8장 본문 (자료 있음) | 12-07 오전 | ❌ |
| 그림 4개 (Mermaid) | 12-07 오전 초안, 재생성 뒤 확정 | ❌ |
| CI·k6·conftest 캡처 | 12-07 오전 | ❌ |
| S4 집계 → 6.2 | 12-07 15시 | ⏳ |
| 전체 재생성 → 2.1·3.3·4.4·5.1 | 12-07 오후 | ⏳ |
| 화면·Discord·plan/apply 캡처 | 재생성 뒤 | ❌ |
| 0·9장, 비용 단가 확인, 증거 마스킹 점검 | 12-08 | ❌ |
| PDF 변환(Mermaid 이미지 포함), 쪽수 확인 | 12-09 | ❌ |
| gitleaks → 공개 → main 병합 → zip | 12-10~11 | ❌ |
