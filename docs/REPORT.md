# GroupBuy Chat 인프라 설계·구축 리포트

- 부제: DKU Solid Cloud에 Terraform으로 구축한 동네 공동구매·실시간 채팅 서비스
- 과목: 인프라 설계 및 구축
- 담당: 남재현 교수님
- 제출일: 2026.12.07
- 학과: 컴퓨터공학과
- 학번: 32227291
- 이름: 노현정
- 저장소: https://github.com/Bsbd0205/groupbuy-chat
- 클라우드: DKU Solid Cloud (Apache CloudStack), Terraform `cloudstack/cloudstack` 0.7.0(패치)

---

## 0. 요약

**서비스.** 용인 수지구 주민이 대용량 생필품을 나눠 사는 동네 공동구매 서비스다(화면에 보이는 서비스 이름은 '동네공구', 프로젝트·저장소 이름은 GroupBuy Chat). 공동구매 글에 참여하면 참여자 채팅방에 자동으로 들어가 실시간으로 대화한다. 마감 직전과 수령 약속 시간에 멈추면 거래가 무산되므로 **1순위는 가용성, 2순위는 성능**으로 정했다(1장).

**구성.** DKU Solid Cloud에 Terraform으로 VPC 하나, 서브넷 2개(web·data), LB, VM 4대(각 1 vCPU·2GiB·15GB)를 만들었다. 과제 할당량(vCPU 4 / 8GiB / 60GB)을 100% 쓴다. 같은 자원으로 앱 서버를 3대 두는 대신 앱 2대(N+1) + DB 주·복제 2대로 나눠, 처리량보다 단일 장애점 제거를 택했다. 서버 배포는 `deploy.sh`, 감시는 Prometheus → Alertmanager → Discord, 알림 경로 자체는 바깥의 healthchecks.io가 감시한다(2장).

**SLO.** 가용성 99.5%/30일, 조회 p95 ≤ 300ms, 쓰기·채팅 전달 p95 ≤ 500ms, 오류율 < 0.5%. 99.9%가 아닌 것은 MySQL 주 서버 승격이 수동이기 때문이다.

**핵심 수치** (앱 서버·MySQL 장애와 시점 복구는 설계 목표 부하 20 RPS · WebSocket 300 · 메시지 약 2개/초를 건 채 측정)

| 수치 | 값 | 근거 |
|---|---|---|
| 처리량 | 145 RPS까지 오류 0 (설계 목표 20 RPS의 7배), 서버 p95 31~33ms | `evidence/load-test-2026-12-04.md` |
| 병목 개선 | 조회 p95 553ms → 65ms (목록 N+1·페이지·인덱스) | 같은 파일 |
| 앱 서버 장애 | 재연결 4.3초, HTTP 9,701건 중 실패 1 | `evidence/failover-2026-12-05.md` E1 |
| MySQL 장애 | 복구 약 92초, 잃은 쓰기 1건 | S1, E4b |
| 시점 복구 | 약 7분, 잃은 데이터 0 | `evidence/backup-pitr-2026-12-05.md` |
| 비정상 외부 통신 감지 | 없음 → 규칙 발화 18초 (Discord 도착은 계산상 약 48초) | S4 |
| 전체 재생성 + 백업 복원 | RTO 28분 52초, 데이터 손실 0, 업로드 이미지 48회 모두 200 | `evidence/recreate-2026-12-07.md` |

**시나리오 (6장).**
- **S1 새벽 MySQL 주 서버 정지:** 목표 15분에 대해 약 92초 만에 복구했고 잃은 쓰기는 1건이었다. 포스트모템에서 복제 서버가 빠진 약 10시간 동안 알림이 없던 것을 찾아, "복제가 없음"을 보는 알림을 만들고 실제로 재현했다(Discord 도착 5분 52초).
- **S4 비정상 외부 통신·시크릿 유출 의심:** 처음에는 감지 수단이 없었다. 지금은 18초 안에 알림 규칙이 발화하고, Discord에는 묶음 대기 30초를 더해 계산상 약 48초에 도착한다. 대응 중 DKU ACL에 송신 기본 거부가 없다는 것을 발견해 모든 서브넷 끝에 거부 규칙을 넣었다. DB 비밀번호는 무중단으로 교체했고(8,507건 중 실패 0), OS 기능이 낸 오탐은 약 23시간 33회에서 약 24.5시간 0회가 됐다.

**남은 위험 상위 3개 (9장).** MySQL 수동 승격, db-2에 몰린 역할(복제·모니터링·백업·이미지), 백업이 같은 VPC 안에만 있음.

---

## 1. 기획·요구사항

> 원본: `docs/REQUIREMENTS.md`. 숫자마다 근거를 붙였고, 근거가 계산이 아니라 판단인 숫자는 **가정**으로 표시했다.

### 1.1 문제와 사용자

| 항목 | 내용 |
|---|---|
| 지역 | 경기 용인시 수지구(단국대 죽전캠퍼스 소재지), 주민 약 37만 명 |
| 사용자 | 20~40대 1~2인 가구, 어린 자녀가 있는 가구, 죽전캠퍼스 학생. 1인 가구는 전국 가구의 36.1%(2024, 국가데이터처) |
| 문제 | 대용량 묶음 상품(생필품·식품)은 단가가 싸지만 혼자 쓰기엔 많다. 지금은 오픈채팅·커뮤니티 글로 사람을 모으는데, 참여자·금액·마감이 정리되지 않고 대화가 흩어진다 |
| 해결 | 공동구매 글(목표 금액·인원·마감) + 참여하면 자동으로 들어가는 참여자 채팅방 + 관심사 소모임 채팅 |
| 사용 패턴 | 저녁에 몰리고, **마감 직전**에 참여·채팅이 급증한다. 수령 약속 시간에는 채팅이 끊기면 안 된다 |

채팅·공동구매 코드는 팀 프로젝트에서 본인이 작성한 부분을 옮겨 왔다(강사 허락, 출처와 범위는 `THIRD_PARTY.md`). 회원·보안·파일 저장·프론트엔드·인프라는 이 과제에서 새로 만들었다.

### 1.2 우선순위와 수치 목표

| 순위 | 선택 | 이유 |
|---|---|---|
| 1 | **가용성** | 마감 직전이나 수령 약속 시간에 멈추면 거래가 무산되고 신뢰를 잃는다. 서버 한 대가 죽어도 대화가 이어져야 한다 |
| 2 | **성능·확장** | 트래픽이 마감 시각에 몰린다. 다만 지역 서비스라 절대량은 작다(1.3) |
| 기본 | 보안 | 결제·실명·주소를 다루지 않는다(이메일, 암호화한 비밀번호, 닉네임만). 네트워크 분리·최소 개방·시크릿 관리는 지킨다 |
| 조건 | 비용 | 우선순위가 아니라 고정 조건이다. 과제용 승인 자원 vCPU 4 / 메모리 8GiB / 디스크 60GB |

**트레이드오프.** VM 4대 중 1대(25%)를 db-2(복제·모니터링)에 쓰고, 앱 서버 2대는 한 대가 죽어도 남은 한 대가 전체 부하를 받도록(N+1) 여유를 둔다. 같은 자원으로 앱 서버를 3대 두면 처리량은 늘지만 DB가 단일 장애점이 된다. 가용성을 위해 최대 처리량을 양보했다.

**SLO (30일 기준)**

| SLI | SLO | 근거 |
|---|---|---|
| 가용성: LB를 거친 API 요청 중 5xx·시간 초과가 아닌 비율 | **99.5%** (허용 중단 약 216분/월) | 아래 |
| API 응답 시간 p95, 조회 | ≤ **300ms** | 사람이 "즉시"로 느끼는 0.1초와 흐름이 끊기지 않는 1초(Nielsen) 사이 |
| API 응답 시간 p95, 참여·작성 | ≤ **500ms** | DB 쓰기·트랜잭션이 있어 조회보다 느슨하게 |
| 채팅 전달 지연 p95 (보낸 사람 → 다른 서버의 받는 사람) | ≤ **500ms** | 1초를 넘으면 대화가 어긋난다. 목표를 정할 때 무부하 단건 측정(LB·VPN 경유, 1회)이 331ms라 여유가 크지 않다고 봤다. 부하 시험의 p95는 65ms(4.1) |
| 피크 오류율 | < **0.5%** | 가용성 SLO와 같은 기준 |

- **99.9%가 아닌 이유:** 한 달 43분만 멈출 수 있다. 앱 서버·Redis는 자동 전환이지만 **MySQL 주 서버는 수동 승격**이고 새벽에 대응할 사람이 없다. 새벽 장애 한 번(알림 후 대응 시작 약 60분 + 전환 15분)으로 43분을 넘는다.
- **99.0%가 아닌 이유:** 한 달 7시간 넘게 멈춰도 된다는 뜻이라, 저녁 마감 시간대 장애를 감수하는 것과 같다.
- 99.5%는 위 장애 1번과 백업 복구 1번(60분)이 한 달에 겹쳐도 135분이라 지킬 수 있다. 이 계산은 장애를 바로 알 수 있다는 전제이므로 알림 경로를 함께 만들었다(6장).

**복구 목표 (RTO·RPO)**

| 장애 | RTO | RPO | 방법 |
|---|---|---|---|
| 앱 서버 1대 | ≤ 30초 | 0 | LB가 다른 서버로 보내고 브라우저가 자동 재연결 |
| Redis 주 서버 | ≤ 30초 | 0 (원본은 MySQL) | Sentinel 자동 전환 |
| MySQL 주 서버 | ≤ 15분 (낮) | ≤ 수 초 | db-2 복제 수동 승격(`deploy.sh db-promote`). 비동기 복제라 마지막 몇 초는 잃을 수 있음 |
| 데이터 삭제 실수·손상 | ≤ 60분 | ≤ 15분 | 매일 전체 백업 + binlog로 실수 직전까지 시점 복구 |

### 1.3 규모 가정과 산정 근거

| 항목 | 값 | 근거 |
|---|---|---|
| 가입자 | 5,000명 | **가정.** 수지구 인구의 약 1.4%. 신규 지역 서비스의 첫해 목표 |
| DAU | 1,000명 | **가정.** 가입자의 20%. 커뮤니티 앱으로는 높게 잡아 부하 쪽으로 보수적 |
| 1인당 하루 API 요청 | 30회 | 화면의 실제 API 호출 수로 계산: 목록 1 + 상세 2 + 채팅방 4 = 한 번 둘러볼 때 7회, 하루 3~4번 + 입퇴장 갱신 |
| 하루 API 요청 / 평균 RPS | 30,000회 / 약 0.5 | 1,000 × 30, 활동 16시간으로 나눔 |
| 피크 RPS | **약 10** | **가정 2개:** 저녁 1시간에 하루의 20%(1.7 RPS), 마감 직전 몇 분은 그 5배(8.3) → 올림 |
| 피크 메시지 | 약 3개/초 | 1인 하루 10개(**가정**)에 같은 비율 적용 |
| 동시 WebSocket | 300 | **가정.** 피크에 DAU의 30%가 채팅방에 머묾 |
| 데이터 증가 | 연 약 2GB | 메시지 0.5KB × 하루 1만 개 × 365일 = 1.8GB. db 디스크 15GB 안 |

- **설계 목표:** 피크의 2배인 **20 RPS를 앱 서버 1대로** SLO 안에서 처리한다(N+1: 한 대가 죽어도 피크 2배까지 버팀). WebSocket 300, 메시지 3개/초(설정값. 실측 평균 약 2개/초, 4.1)를 함께 건다.
- **민감도:** 근거가 가장 약한 숫자는 가입자 수다. 10배(100 RPS)까지 부하를 올려 어디가 먼저 막히는지 측정했다(4.1). 결과는 145 RPS까지 오류 0이라, 가입자 가정이 10배 틀려도 **요청 처리량으로는** 구성을 바꾸지 않아도 된다. 다만 WebSocket 3,000 연결은 측정하지 못했다(7.3, 9.1).

---

<div class="wide">

## 2. 인프라 설계

### 2.1 전체 구성도

VPC 하나 안에 서브넷을 역할별로 둘 나눴다. **web**(10.10.1.0/24)에는 사용자 요청을 받는 앱 서버 2대, **data**(10.10.2.0/24)에는 DB 서버 2대가 있다. 바깥에서 들어오는 길은 공인 IP 두 개뿐이다. 서비스용 IP는 LB(80 → 앱 8080)로, 관리용 IP는 앱 서버 SSH(2201·2202)로만 이어진다. DB 서버에는 공인 IP가 없고 app-1을 거쳐서만 들어간다. 가상 라우터는 2대(Redundant VPC, DKU 제공 기능)라 라우터 하나가 죽어도 경로가 유지되도록 했다(직접 시험하지는 않음).

VM 4대는 모두 같은 크기(1 vCPU·2GiB·15GB)다. 사설 IP는 Terraform에서 고정(`cidrhost`)해, 다시 만들어도 설정 파일과 감시 대상 주소가 바뀌지 않는다.

**그림 1. 전체 구성 (12-07 재생성 뒤 기준, 관리 포트 8081·NFS 포함)**

```mermaid
flowchart LR
  user["사용자 브라우저<br/>(학내 VPN)<br/>HTTP · WebSocket"]
  admin["관리자 노트북<br/>(VPN) SSH"]
  ext["Discord 웹훅<br/>healthchecks.io<br/>(https 443)"]

  subgraph vpc["VPC 10.10.0.0/16 · 가상 라우터 2대 (Redundant)"]
    lb["LB 공인 IP :80<br/>leastconn → :8080"]
    pf["관리 공인 IP<br/>:2201 → app-1:22<br/>:2202 → app-2:22"]
    subgraph web["web 10.10.1.0/24<br/>ACL: 외부 https 송신 금지<br/>900 deny-all"]
      app1["app-1<br/>백엔드 :8080<br/>관리 :8081 · Sentinel"]
      app2["app-2<br/>백엔드 :8080<br/>관리 :8081"]
    end
    subgraph data["data 10.10.2.0/24<br/>ACL: web 에서만 인바운드"]
      db1["db-1<br/>MySQL 주 · Redis 주 · Sentinel<br/>↓ GTID 복제 · Redis 복제"]
      db2["db-2<br/>MySQL 복제 · Redis 복제 · Sentinel<br/>Prometheus · Grafana · Alertmanager<br/>매일 백업 · 업로드 공유(NFS)"]
    end
  end

  user --> lb
  lb --> app1
  lb --> app2
  admin --> pf
  pf --> app1
  pf --> app2
  web -->|"3306 · 6379 · 26379<br/>NFS 2049<br/>SSH(app-1 경유)"| data
  data -.->|"지표 수집<br/>8081 · 9100"| web
  db2 --> ext
```

| 서버 | 역할 | 크기 |
|---|---|---|
| app-1 · app-2 | Spring Boot 백엔드 + 정적 프론트엔드(같은 주소), 외부 통신 감시. app-1은 Sentinel 세 번째 표, SSH 경유지 | 1 vCPU · 2GiB · 15GB |
| db-1 | MySQL 주, Redis 주, Sentinel | 같음 |
| db-2 | MySQL 복제(GTID), Redis 복제, Sentinel, Prometheus·Grafana·Alertmanager, 매일 백업, 업로드 이미지 공유(NFS) | 같음 |

</div>

### 2.2 워크플로우 도식

세 그림은 각각 사용자의 요청, 코드의 변경, 장애의 대응이 어디를 거쳐 가는지 보여 준다.

- **그림 2 요청 처리:** API 요청과 WebSocket 연결은 모두 LB를 거쳐 앱 서버 한 대로 간다. 채팅 메시지는 먼저 MySQL에 저장하고(원본), Redis Pub/Sub로 모든 앱 서버에 퍼뜨린다. 그래서 다른 서버에 붙은 사용자도 같은 메시지를 받는다. STOMP 브로커가 서버 메모리 안에 있어서 이 단계가 없으면 같은 서버 사용자에게만 간다. Redis 발행이 실패하면 같은 서버에만 보내고, Redis가 돌아오면 `RESYNC` 신호로 화면이 MySQL에서 다시 읽게 한다(장애 시험 E3에서 찾은 문제).
- **그림 3 배포:** 커밋 전 훅과 CI가 시크릿·정책·테스트를 먼저 막는다. 인프라는 노트북에서 `terraform plan`을 정책으로 검사하고 **사람이 확인한 뒤에만** apply 한다(클라우드 API가 VPN 안에서만 열려 CI에는 apply가 없다). 서버 소프트웨어는 `deploy.sh`가 배포하고, 앱은 한 대씩 바꾸며 새 서버가 준비(`/readyz`)되어야 다음 서버로 넘어간다.
- **그림 4 대응:** 감시 → 알림 → 런북 → 조치 → 확인 → 포스트모템으로 이어지고, 포스트모템에서 나온 새 알림·정책·테스트가 다시 감시로 돌아간다. 알림 경로(Prometheus·Alertmanager) 자체가 죽는 경우는 바깥의 healthchecks.io가 생존 신호 끊김으로 잡는다.

**그림 2. 요청 처리 흐름 (채팅 메시지가 다른 서버의 사용자에게 가는 경로 포함)**

```mermaid
sequenceDiagram
  autonumber
  participant A as 사용자 A (app-1에 연결)
  participant LB as LB :80
  participant S1 as app-1
  participant R as Redis 주 (Sentinel로 찾음)
  participant M as MySQL 주
  participant S2 as app-2
  participant B as 사용자 B (app-2에 연결)

  A->>LB: GET /api/v1/group-buying (JWT)
  LB->>S1: leastconn으로 선택
  S1->>M: 목록 1쿼리 + 작성자·메시지 수 묶음 쿼리
  S1-->>A: 200 (페이지 20개)
  Note over A,S1: WebSocket(STOMP)도 LB를 거쳐 연결, 연결 유지(heart-beat 10초)
  A->>S1: SEND /app/chat/message
  S1->>M: 메시지 저장 (원본)
  S1->>R: PUBLISH chat:broadcast
  R-->>S1: 구독 전달
  R-->>S2: 구독 전달
  S1-->>A: MESSAGE (자기 구독자)
  S2-->>B: MESSAGE (자기 구독자)
  Note over S1,S2: Redis 발행 실패 시: 같은 서버에만 전달하고 방을 기억<br/>Redis 복구 뒤 RESYNC 발행 → 화면이 MySQL에서 최근 메시지를 다시 읽음
```

**그림 3. 배포 흐름**

```mermaid
flowchart TB
  subgraph code["1. 코드"]
    direction LR
    dev["코드 수정<br/>(노트북)"] --> hook["커밋 전 훅<br/>gitleaks"] --> push["git push / PR"]
  end
  subgraph ci["2. CI (GitHub Actions, push·PR마다) · 모두 통과해야 3으로, 실패하면 1로"]
    direction LR
    jobs["terraform: fmt · validate · tflint · trivy · conftest verify<br/>backend: build · test<br/>gitleaks: 이력 전체"]
  end
  subgraph infra["3. 인프라 (노트북, VPN) · 거부하면 1로"]
    direction LR
    plan["terraform plan<br/>→ conftest test"] --> human(["사람이<br/>plan 확인"])
    human -->|승인| apply["terraform apply<br/>VPC · ACL · LB · VM 4대"]
  end
  subgraph svc["4. 서비스 (config/deploy.sh)"]
    direction LR
    db["db → sentinel<br/>MySQL · Redis<br/>모니터링 · NFS"] --> img["이미지 빌드·전송<br/>(태그 = 커밋 해시)"]
    img --> roll["app 서버<br/>한 대씩 교체<br/>/readyz 확인 후 다음"] --> check["확인<br/>status · 스모크<br/>수집 대상 up"]
  end
  code --> ci
  ci --> infra
  infra --> svc
```

**그림 4. 장애·보안 사고 대응 흐름**

```mermaid
flowchart LR
  subgraph detect["감지"]
    direction TB
    m["지표<br/>앱 · node · mysqld · redis<br/>외부 통신 카운터"] --> p["Prometheus 규칙<br/>(SLO·RTO 기준, 기록 규칙 포함 23개)"]
    p --> am["Alertmanager"]
    am -->|한글 템플릿| dc["Discord"]
    am -->|Watchdog 1분마다| hc["healthchecks.io"]
    hc -->|신호 끊기면| mail["Discord · 이메일<br/>(알림 경로 자체 장애)"]
  end
  subgraph respond["대응"]
    direction TB
    rb["런북<br/>RUNBOOK-*.md"] --> act["조치 도구<br/>db-promote · db-rejoin · pitr<br/>rotate-secret · ACL apply"]
    act --> ver["확인<br/>체크섬 · 복제 상태 · 부하 중 실패율"]
    ver --> pm["포스트모템 scenarios/S1 · S4<br/>→ 새 알림·정책·테스트를 감지에 추가"]
  end
  detect -->|알림 받음| respond
```

**알림 경로가 실제로 동작한 기록 (12-07 전체 재생성).** destroy로 db-2(Prometheus·Alertmanager)가 사라진 동안에도 바깥의 healthchecks.io가 생존 신호 끊김을 16:10에 알렸고, `deploy.sh db`로 Alertmanager가 다시 뜨자 16:29에 복구를 알렸다. 이어서 배포 순서상 예상된 알림과 진짜 문제(`UnexpectedEgress`, 3.3 문제 3)가 Discord로 왔고 모두 복구됐다.

![그림 5. healthchecks.io: 16:10 up→down, 16:29 down→up](../evidence/captures/healthchecks-down-up.png)

<div class="figgroup">
<figure><img src="../evidence/captures/discord-recreate-1.png" alt="그림 6. Discord: 알림 경로 끊김 → AppDown → 경로 복구 → UploadsNotShared·EgressMonitorBroken"><figcaption>그림 6. Discord: 알림 경로 끊김 → AppDown → 경로 복구 → UploadsNotShared·EgressMonitorBroken</figcaption></figure>
<div class="figrow">
<figure><img src="../evidence/captures/discord-recreate-2.png" alt="그림 7. Discord: UnexpectedEgress(motd-news), RecreateTest"><figcaption>그림 7. Discord: UnexpectedEgress(motd-news), RecreateTest</figcaption></figure>
<figure><img src="../evidence/captures/discord-recreate-3.png" alt="그림 8. Discord: 모두 복구"><figcaption>그림 8. Discord: 모두 복구</figcaption></figure>
</div>
</div>

### 2.3 이중화와 SPOF 제거

구성요소마다 "죽으면 무엇이 멈추나"를 먼저 정하고, 할당량 안에서 없앨 수 있는 단일 장애점은 없앴다. 앱 서버·Redis·MySQL의 측정값은 부하(20 RPS · WebSocket 300)를 건 채 실제로 죽여서 얻었다(4.2). 알림 경로는 12-07 전체 재생성 때, 데이터 복구는 복구 시험(4.4)에서 확인한 값이다.

| 구성요소 | 이중화 | 죽으면 | 측정 | 남는 위험 |
|---|---|---|---|---|
| 앱 서버 | 2대 + LB(leastconn). 한 대로 설계 목표 20 RPS를 받도록 N+1 | 다른 서버로 자동. 브라우저가 재연결 | 종료 4.3초, 응답 없음 약 18초. 한 대로 20 RPS(CPU 15%) | LB 헬스 체크가 없어, 응답 없는 서버로 이미 보낸 요청은 제한시간까지 기다림 |
| Redis | 주·복제 + Sentinel 3개(db-1·db-2·app-1, quorum 2) | Sentinel이 자동 승격, 앱은 Sentinel로 새 주 서버를 찾음 | 전환 8초, 메시지 누락 0 | — |
| MySQL | 주·복제(GTID 비동기) + 승격 도구·런북 | **서비스 전체 중단**. 알림을 받은 사람이 `db-promote` | 약 92초(대응 시간 제외), 잃은 쓰기 1건 | 승격이 수동. 비동기라 마지막 몇 초는 잃을 수 있음 |
| 데이터 | 매일 전체 백업 + binlog 3일 | 실수로 지운 데이터를 직전까지 복구 | 부하 중 246행 → 약 7분, 손실 0 | 백업이 같은 VPC 안 |
| 알림 경로 | 바깥 healthchecks.io가 생존 신호를 감시 | Prometheus·Alertmanager가 죽어도 바깥에서 알림 | 12-07 재생성 때 실제로 끊김·복구 알림 도착 | — |
| LB·가상 라우터 | DKU가 제공(라우터 2대) | 우리 쪽에서 바꿀 수 없음 | 시험하지 않음 | 제공자 의존 |
| db-2의 부가 역할 | 없음 | 모니터링·알림·백업·업로드 이미지 조회가 함께 멈춤. 글·채팅은 계속 | — | 9.1 |

**설계 판단.** 자동 전환을 둔 Redis와 두지 않은 MySQL의 차이는 투표할 수 있는 수다. Redis는 Sentinel 3개가 투표해 과반이 동의해야 승격한다. MySQL을 같은 방식으로 자동 전환하려면 투표 구조와 서버 3대 이상이 필요하다. DB 서버 2대에서 자동 전환하면 네트워크만 끊긴 경우 두 서버가 함께 쓰기를 받는 위험(split-brain)이 생긴다. 그래서 MySQL은 "빨리 알리고 사람이 도구로 승격"하는 쪽을 택했고, 그 대가를 SLO(99.5%)에 반영했다(1.2).

### 2.4 부하 분산·확장·캐시

**부하 분산.** LB는 `leastconn`(연결이 적은 서버로)이다. 채팅 WebSocket은 오래 유지되므로, 요청 수가 아니라 연결 수로 나눠야 한 서버에 연결이 쌓이지 않는다. 다만 측정해 보니 짧은 HTTP 요청이 WebSocket이 적은 서버로 몰렸다(20 RPS에서 100:0, 4.1). 한 대가 100 RPS를 CPU 30%로 처리해 지금은 문제가 아니다. 장애 뒤 다시 켜진 서버로 새 연결이 먼저 가서 다시 나뉜다는 장점도 E1에서 확인했다. 그래서 그대로 두었다.

**수평 확장.** 앱 서버는 상태를 갖지 않는다. 로그인은 JWT(서버에 세션 없음), 채팅 전달은 Redis Pub/Sub, 업로드 이미지는 db-2의 공유 디렉터리(NFS)라 어느 서버로 가도 같은 결과다. 그래서 `app_count`(Terraform 변수)만 늘리면 된다. 다만 지금은 할당량 4 vCPU를 다 써서, 3대로 늘리면 예산 정책이 plan을 막는다(3.4). 할당량을 늘린 뒤의 일이다. 업로드 이미지는 처음에 서버마다 따로 저장돼 두 번에 한 번 404 였는데(12-06 발견), 공유 디렉터리로 고친 뒤 재생성에서 48회 모두 200을 확인했다.

**캐시.** 지금은 읽기 캐시를 두지 않는다. 원래 Redis에 방마다 최근 메시지 100개를 캐시했지만, Redis 전환 시험(E3)에서 전환 중 저장에 실패한 메시지가 캐시에서 빠진 채 남아 방에 다시 들어와도 보이지 않는 것을 찾았다. 캐시를 맞게 유지하는 비용보다 MySQL에서 바로 읽는 비용이 작았다. `chat_message(chat_room_id, created_at)` 인덱스로 최근 100개를 읽고, 부하 중 전체 조회 p95 44ms(서버 측)로 SLO 300ms 안이다. 그래서 캐시 히트율은 측정 대상이 없다. Redis는 서버 간 채팅 전달(Pub/Sub)과 접속자 집합에만 쓴다. 성능을 바꾼 것은 캐시가 아니라 목록 N+1 제거·페이지·인덱스였다(553ms → 65ms, 4.1).

### 2.5 네트워크와 접근 경로 분리

`terraform/network.tf`의 ACL 규칙(번호 순서대로 평가). 송신은 허용 목록을 쓰고 끝에 900번 거부를 둔다. DKU ACL에는 송신 기본 거부가 없다는 것을 S4에서 발견했기 때문이다.

| 서브넷 | 들어오는 것 (출발지) | 나가는 것 |
|---|---|---|
| web (앱) | 8080 ← LB 경유 서비스 대역 / 22 ← VPN 관리 대역 / 8081·9100 ← data(Prometheus 수집) / 26379 ← data(Sentinel) / ICMP ← VPC | VPC 내부, http 80(보안 업데이트), DNS, NTP. **외부 https 불가**. 나머지 거부(900) |
| data (DB·모니터링) | 3306·6379·26379·2049(NFS) ← web / 22 ← web(app-1 경유) / 3000 ← web(Grafana 터널) / ICMP ← VPC | 위 + https 443(Discord·healthchecks.io 알림, 이미지 받기). 나머지 거부(900) |

| 경로 | 누가 | 어떻게 |
|---|---|---|
| 서비스 | 사용자 | 서비스 공인 IP:80 → LB → 앱 8080. 지표·관리 기능(8081)과 swagger는 LB로 보이지 않음(재생성 뒤 404 확인) |
| 관리 | 관리자 | VPN → 관리 공인 IP:2201·2202 → 앱 서버 SSH(키만). DB는 app-1을 경유. 공인 22 → 22 포워딩은 정책으로 금지 |
| 감시 | Prometheus(db-2) | data → web 8081·9100만 |
| 알림 | Alertmanager(db-2) | data 서브넷의 외부 443만 |

앱 서버에서 외부 https를 막은 것은 S4의 대응이다. 사용자 요청을 직접 받는 앱 서버가 침해돼도 https로 데이터를 내보낼 수 없고, 허용 목록 밖으로 나가려는 시도는 18초 안에 알림 규칙이 발화한다(Discord 도착은 계산상 약 48초, 6.2).

### 2.6 대안 비교와 트레이드오프

| 결정 | 고른 것 | 대안 | 고른 이유 / 대가 |
|---|---|---|---|
| VM 4대 배분 | 앱 2 + DB 주·복제 2 | 앱 3 + DB 1 | 처리량보다 DB 단일 장애점 제거. 측정상 앱 한 대가 약 100 RPS를 CPU 30%로 처리해(4.1) 앱 3대가 필요 없음 |
| MySQL 전환 | 수동 승격 + 알림 + 도구 | 자동 전환(Orchestrator 등) | 서버 2대에서는 split-brain 위험. 대가: 새벽 RTO가 사람에 좌우 → SLO 99.5% |
| 실행 환경 | VM + Docker Compose | 쿠버네티스 | 4 vCPU에서 컨트롤 플레인이 자원 대부분을 씀. 대가: 배포·교체를 `deploy.sh`로 직접 구현 |
| 최근 메시지 | MySQL에서 바로 읽기 | Redis 캐시 | 장애 중 캐시 누락(E3). 대가: DB 읽기 증가. 인덱스로 SLO 안 |
| 업로드 이미지 | db-2 NFS 공유 | DB에 저장, 객체 저장소 | 할당량 안에서 VM·앱 코드 변경 없음. 대가: db-2가 죽으면 이미지 조회 실패(soft 마운트라 요청이 쌓이지는 않음) |
| 모니터링 위치 | db-2(복제 서버)에 같이 | 별도 VM | 할당량 부족. 대가: db-2에 역할이 몰림 → 알림 경로는 바깥 healthchecks.io로 보완 |
| LB 알고리즘 | leastconn 유지 | roundrobin | WebSocket 연결 수로 나눔, 복구된 서버로 재분배. 대가: HTTP 쏠림(지금 용량에선 무해) |
| 송신 제한 | 허용 목록 + 900 거부, 앱 서버 외부 https 차단 | 송신 열어 둠 | 침해 시 유출 경로 차단. 대가: 앱 서버가 Docker Hub에서 받지 못해 Sentinel 이미지를 db-1에서 옮겨야 함(재생성 때 발견) |

---

## 3. Terraform 구축과 재현

### 3.1 서비스 동작

재생성 뒤 운영 LB에서 `tests/ui-e2e.mjs`(Playwright, 사용자 2명)로 찍은 화면이다(12-07 17:04). 주최자가 글을 만들고, 참여자가 참여하면 참여자 채팅방에 자동으로 들어가 실시간으로 대화한다. 참여자가 보낸 `<b>xss</b>`는 태그로 실행되지 않고 글자 그대로 보인다. 같은 날 API·STOMP 스모크 테스트(`tests/e2e-smoke.mjs`)도 12개 모두 통과했다.

![그림 9. 공동구매 목록](../evidence/captures/ui-3-list.png)

![그림 10. 상세 (참여 후): 모인 금액·참여 인원·참여자 목록](../evidence/captures/ui-4-detail-joined.png)

![그림 11. 채팅 (주최자 화면)](../evidence/captures/ui-5-chat-host.png)

![그림 12. 채팅 (참여자 화면, 다른 사용자)](../evidence/captures/ui-6-chat-guest.png)

### 3.2 Terraform 구성

자원 정의 12개(apply 하면 16개)를 역할별 파일로 나눴다. `versions.tf`는 Terraform 1.6 이상, provider `~> 0.7.0`을 고정한다.

| 파일 | 담은 것 | 핵심 |
|---|---|---|
| `network.tf` | VPC, 서브넷 2개, 서브넷별 ACL과 규칙 | ACL 규칙을 표(`locals`)로 쓰고 `dynamic` 블록으로 펼침. 규칙 하나를 더할 때 한 줄만 고침 |
| `compute.tf` | SSH 키, VM 4대(`app`는 `count`, `db`는 `for_each`) | 사설 IP를 `cidrhost`로 고정, `expunge = true`(destroy 때 디스크까지 지워 할당량 반환) |
| `loadbalancer.tf` | 공인 IP 2개, LB 규칙(80 → 8080, leastconn), SSH 포트 포워딩 | 포워딩 포트는 `ssh_mgmt_port_base + 번호`로 계산 |
| `variables.tf` / `outputs.tf` | 입력 20개, 출력 5개(서비스 주소, 사설 IP, `~/.ssh/config` 설정) | 3.4 |
| `templates/cloud-init.yaml.tftpl` | VM 첫 부팅 설정 | 비밀번호 로그인 차단, SSH 하드닝, Docker·node-exporter·fail2ban, MTU 1450 |

**DKU에서 실제로 부딪힌 것.** 문서에 없고 apply 해 보고서야 알게 된 세 가지를 코드에 반영했다.
- provider 0.7.0이 LB 규칙을 읽을 때 DKU 계정에서 막힌 API를 불러 nil 포인터로 죽는다. nil 검사 한 줄을 넣은 빌드를 쓴다(`terraform/provider-patch/`, 패치와 출처 고지).
- 고정 크기 오퍼링은 루트 디스크가 20GB로 고정돼 4대면 80GB로 예산을 넘는다. Custom 오퍼링으로 1 vCPU·2GiB·15GB를 지정한다.
- VPC 경로 MTU는 1450 인데 VM은 1500을 받아 큰 패킷이 조용히 버려졌다(user-data, apt, ssh 키 교환 실패). cloud-init으로 MTU를 맞추고 user-data를 gzip으로 줄였다.

**Terraform과 `deploy.sh`의 경계.** Terraform은 클라우드 자원(네트워크·VM·LB·ACL)만 만든다. 서버 안의 소프트웨어(MySQL·Redis·앱·모니터링)는 `config/deploy.sh`가 ssh로 배포한다. user-data를 바꾸면 VM이 다시 만들어지기 때문에, 자주 바뀌는 설정을 Terraform에 넣으면 설정 하나 고칠 때마다 서버가 지워진다. 그래서 cloud-init에는 거의 바뀌지 않는 OS 설정만 두었다. S1·S4 대응도 이 경계를 따랐다. S1은 서버 설정만 바꿨고(Terraform 변경 없음), S4는 ACL만 바꿨다(plan 세 번 모두 "1 to change", VM 재생성 없음).

### 3.3 destroy 후 재생성

> 근거: `evidence/recreate-2026-12-03.md`, `evidence/recreate-2026-12-07.md`, 절차 `docs/RUNBOOK-full-rebuild.md`.

두 번 지우고 다시 만들었다. 12-03은 빈 상태에서 서비스까지 656초였다. 12-07은 **최종 코드**(S4 송신 차단, 관리 포트 8081, 업로드 공유 NFS)로 다시 만들고 **백업에서 데이터까지 되살리는** 재해 복구 시험으로 했다.

| 단계 | 시간 | 결과 |
|---|---|---|
| 지우기 전 | — | 전체 덤프(노트북·db-2, 체크섬 일치), 테이블 8개 기대 체크섬, 업로드 파일. 이후 쓰기 없음 |
| `terraform apply` (destroy) | 129초 | 16개 삭제 |
| plan 확인·승인 | 164초 | 새 plan 16개 생성, conftest 15/15 |
| `terraform apply` (create) | 151초 | 16개 생성 |
| VM 준비 (cloud-init) | 166초 | 4대 모두 MTU 1450, docker·node-exporter |
| (작업 도구 대기 실패) | 약 8분 | 준비 완료를 기다리는 명령이 실패해 다시 확인한 시간. 서버는 이미 준비돼 있었음 |
| `deploy.sh db` · `sentinel` | 313초 | 문제 1·2를 고치고 다시 실행한 시간 포함 |
| `restore-full` | 74초 | 앱 DB만 넣기 10초, 주·복제 체크섬 일치, **기대 체크섬과 테이블별 일치**, 업로드 6개 → 공유 디렉터리 |
| `deploy.sh app` | 221초 | 새 이미지, 두 대 모두 NFS 마운트, ready |
| **RTO (destroy 시작 → 데이터 복원·서비스 정상)** | **28분 52초** | 승인 대기·작업 도구 문제(약 11분)를 빼면 약 18분 |
| **데이터 손실** | **0** | 백업 이후 쓰기 없음, 체크섬 일치 |

**재생성 뒤 확인:** `terraform plan`이 No changes. LB로 화면·`/livez`·`/readyz`·목록 API 200, `/actuator/*`·swagger 404. Prometheus 대상 11개 up(앱은 8081). MySQL 복제 지연 0, Sentinel 3개. 스모크 테스트 12개 통과. 업로드 이미지 6개를 LB로 8번씩 요청해 **48회 모두 200**(재생성 전에는 두 번에 한 번 404). healthchecks.io가 생존 신호 끊김(16:10, destroy 시작 약 3분 뒤)과 복구(16:29)를 알렸다. Prometheus·Alertmanager가 사라진 동안에도 바깥에서 알림이 온 것이다.

**재생성으로 드러난 문제 3개.** 12-03 이후 추가한 기능은 운영 중인 서버에 덧붙여 적용하거나(S4 송신 차단·OS 기능 끄기) 로컬에서만 시험했을 뿐(NFS), 빈 VM에서 처음부터 만들어 보지 않았다.

| # | 문제 | 왜 숨어 있었나 | 조치 |
|---|---|---|---|
| 1 | `deploy.sh db`가 NFS 공유 설정에서 실패 | Ubuntu 기본 이미지에 `/etc/exports.d`가 없음. 로컬 시험(컨테이너)은 이 단계까지 오지 못했음 | 디렉터리를 먼저 만들게 수정 |
| 2 | app-1의 Sentinel이 이미지를 받지 못함 | S4에서 앱 서버의 외부 https를 막았는데, 옛 app-1에는 막기 전에 받아 둔 이미지가 있었음 | db-1의 같은 이미지를 노트북을 거쳐 옮김. 송신 차단은 유지 |
| 3 | 배포 직후 두 앱 서버에서 `UnexpectedEgress` | 새 VM에서 이미 실행 중이던 Ubuntu 기능(motd-news)을 `systemctl mask`가 멈추지 않음. 12-06 시험은 실행 중인 것이 없는 서버에서 했음 | `mask --now`. 감시가 새 서버에서도 차단된 시도를 잡아낸 것은 의도대로 |

이 밖에 배포 순서상 잠깐 비는 상태가 예상된 알림 4개(`AppDown` 2대, `UploadsNotShared`, `EgressMonitorBroken`)로 Discord에 갔다. 모두 정상이 되면서 해제됐다. 계획된 재생성 때는 이 알림들을 묶어 두도록(silence) 런북에 추가했다. 진짜 문제(3)가 예상된 알림 사이에 섞이면 구분이 어렵기 때문이다.

![그림 13. destroy plan → destroy 129초 → conftest 15/15 → apply 151초 → plan No changes (실제 출력에서 resource 줄만 남김)](../evidence/captures/recreate-terraform.png)

![그림 14. restore-full: 기대 체크섬과 테이블별 일치, 업로드 6개 → 이미지 6개 × LB 8회 모두 200, 관리 경로 404](../evidence/captures/recreate-restore-verify.png)

![그림 15. 재생성 뒤 Prometheus 대상 11개 모두 UP, 앱은 관리 포트 8081](../evidence/captures/prometheus-targets.png)

### 3.4 fmt·validate·변수 분리

**변수 분리.** 환경마다 다른 값과 비밀은 코드 밖에 둔다.
- 저장소에는 `terraform.tfvars.example`만 있다. 실제 `terraform.tfvars`(관리 대역 등)와 state, plan 파일은 `.gitignore` 대상이고, gitleaks가 이력 전체를 검사한다.
- CloudStack API 키는 파일에 두지 않고 환경변수(`CLOUDSTACK_API_KEY`·`CLOUDSTACK_SECRET_KEY`)로만 읽는다.
- 변수 20개 중 19개는 기본값이 있어, 반드시 넣어야 하는 값은 관리 대역(`admin_cidrs`) 하나다.

**변수 검증.** 잘못된 값은 plan 전에 막는다(`validation` 4개).

| 변수 | 막는 것 |
|---|---|
| `admin_cidrs` | 비어 있거나 `0.0.0.0/0`(SSH를 인터넷에 공개) |
| `app_count` | 2대 미만(N+1이 깨짐) 또는 3대 초과 |
| `vm_memory_mb` | DKU Custom 오퍼링 최소값 1024MiB 미만 |
| `name_prefix` | VM hostname으로 못 쓰는 이름 |

변수 하나로는 볼 수 없는 조건(4대 합계 예산, 서브넷 간 규칙)은 plan JSON을 보는 conftest 정책이 맡는다(5.3). 예를 들어 `app_count = 3`은 변수 검증은 통과하지만 vCPU 합계 5로 정책에서 막힌다.

**자동 검사.** push·PR마다 CI가 `terraform fmt -check -recursive` → `init -backend=false` → `validate` → tflint → trivy config → `conftest verify` 순서로 돌린다. 하나라도 실패하면 병합 전에 보인다. 제출 직전 커밋(`070f98f`, ci #42)에서 세 작업과 terraform 단계(fmt·init·validate·tflint·trivy config·conftest verify)가 모두 통과했다(그림 16). 단계별 결과는 `final/07-ci-run-42.txt`에 있다(부록 B). 클라우드 API가 VPN 안에서만 열려 CI는 plan·apply를 하지 않는다. plan과 실제 plan에 대한 정책 검사는 노트북에서 하고, 결과(`conftest test tfplan.json`, 최종 15/15)를 `evidence/static-analysis/`에 남겼다.

![그림 16. GitHub Actions 실행 목록: 맨 위 ci #42가 제출 직전 커밋 070f98f(12-07 21:00, 53초). push·PR마다 terraform·backend·gitleaks 검사](../evidence/captures/ci-actions.png)

---

## 4. 검증과 수치

### 4.1 부하 테스트와 병목 분석

> 도구: k6 v1.3.0, 시나리오 `tests/load/k6-mixed.js`(조회 90% · 쓰기 10%, WebSocket 300개, 메시지 설정 3개/초). 연결마다 첫 전송 시점을 무작위로 두기 때문에 5분 동안 실제로 보낸 메시지는 600건, **약 2.0개/초**였다(그림 17의 `chat_sent`. k6가 보이는 1.84개/초는 준비 시간까지 넣은 전체 평균). 이 리포트에서 "메시지 약 2개/초"는 이 실측값이다. 피크 가정(3개/초)의 채팅 부하는 검증하지 못했다(9.1).
> 서버 측 값은 Prometheus 히스토그램(`tests/load/server-stats.py`). 근거: `evidence/load-baseline-2026-12-04.md`, `evidence/load-test-2026-12-04.md`.

**측정 도구부터 검증했다.** 부하 발생용 VM을 둘 예산이 없어 PC에서 VPN을 거쳐 보낸다. 그래서 먼저 "이 경로를 어디까지 믿을 수 있나"를 쟀다.
- LB(가상 라우터 haproxy)는 응답마다 `connection: close`를 붙인다. 요청 1개가 새 TCP 연결 1개다.
- k6를 Docker Desktop에서 돌리면 초당 40 연결부터 2.4~16.6%가 연결 단계에서 실패했다. 같은 스크립트를 VPC 안·PC·Docker 세 곳에서 돌려 비교하니 Docker(WSL2 NAT)에서만 실패했다. 그래서 k6는 Windows에서 직접 돌린다.
- PC 직접 실행은 약 180 RPS까지 실패 0이다. 다만 PC 측 p95에는 **VPN 구간이 섞이고, 그 크기가 측정 때마다 달랐다**. 부하 경로 확인(health만 호출, LB가 요청마다 연결을 닫아 매번 새 TCP 연결)에서는 p95 150~190ms(같은 조건 VPC 안 9ms)였고, 같은 날 20 RPS 시험의 조회는 PC 65ms / 서버 44ms였다. 그래서 SLO는 PC 측 값과 서버 측 값을 함께 보고 판정한다.

**개선 전 (20 RPS · 연결 300 · 5분):** 조회 p95 **553ms로 SLO(300ms) 위반**, 채팅 전달은 표본 0으로 측정 불가.

| 원인 | 찾은 방법 | 조치 |
|---|---|---|
| 공동구매 목록이 페이지를 무시하고 글 전체를 반환. 글마다 작성자 조회·메시지 수 `COUNT`를 따로 실행(글 119개에 쿼리 239개). `chat_message`에 방 인덱스가 없어 `COUNT`가 전체 스캔 | 경로별 서버 p95(목록만 601ms), MySQL 초당 쿼리 940개(20 RPS 인데) | 최신순 페이지(기본 20·최대 50·`hasNext`), 묶음 쿼리, 인덱스 2개. 쿼리 수를 세는 테스트(글 20개에 SQL 3개 이하) |
| 조용한 WebSocket이 50초마다 끊김. 재연결 사이에 온 메시지는 화면에 안 나옴 | 연결 300개가 모두 50.07초에 끊김 → 아무것도 안 보내는 연결 / 20초마다 보내는 연결 비교로 LB 유휴 제한 50초 확정 | STOMP heart-beat(뒤에 10초로 줄임), 재연결 때 최근 메시지 다시 불러오기 |

목록 문제는 글이 쌓일수록 계속 느려지는 구조라, 지금 통과해도 시간이 지나면 반드시 SLO를 깨는 병목이었다.

**개선 후 (같은 조건)**

| 지표 | 개선 전 | 개선 후 | SLO |
|---|---|---|---|
| 조회 p95 (PC / 서버) | 553 / 514ms ✗ | **65 / 44ms ✓** | 300ms |
| 쓰기 p95 (PC) | 70ms | 71ms ✓ | 500ms |
| 채팅 전달 p95 | 측정 불가 | **65ms ✓** (17,303건) | 500ms |
| 오류율 | 0% | 0% (6,110건) ✓ | < 0.5% |
| MySQL 쿼리/초 | 940 | 275 | |
| 앱 VM CPU 최대 (시험 전체) | 56% | 38% | |

**용량 한계 (20 → 150 RPS, 6분, 연결 300 유지):** 145 RPS까지 실패 0, 서버 GET p95 31~33ms로 일정, 앱 CPU 27~35%(30초 간격 표본. 101 RPS를 받은 app-2가 29%), DB 커넥션 대기 0, db-1 CPU 36%. 마지막 구간에서 PC 측 p95만 101ms로 오른 것은 서버 측 값이 그대로라 VPN·부하 생성 쪽이다. **설계 목표의 7배, 10배 성장(100 RPS)도 SLO 안**이며, 한계 지점은 PC가 만들 수 있는 부하 밖에 있다. 3,000 연결 조건은 측정하지 못했다(9장 남은 위험).

![그림 17. k6 개선 후 20 RPS: 임계값(SLO) 5개 모두 통과, 6,110건 중 실패 0, 채팅 전달 17,303건](../evidence/captures/k6-after-20rps.png)

**관찰: LB 분배 쏠림.** 20 RPS 시험에서 HTTP가 app-2에 100% 갔다. LB가 `leastconn`이라 오래 유지되는 WebSocket 수까지 세기 때문이다. 한 대가 100 RPS를 CPU 30%로 처리해 지금 용량에서는 문제가 아니고, 장애 뒤 복구된 서버로 새 연결이 먼저 가는 장점이 있어 그대로 두었다(2.6).

### 4.2 장애 주입과 페일오버

> 모든 시험은 설계 목표 부하(20 RPS · WebSocket 300 · 메시지 약 2개/초)를 건 상태에서 장애를 넣었다. 근거: `evidence/failover-2026-12-05.md`.

| 시험 | 장애 | HTTP 실패 | 채팅 | 복구 | 목표 |
|---|---|---|---|---|---|
| E1 | app-1 강제 종료 | 9,701건 중 1 | 끊긴 149개가 **4.3초** 안에 app-2로 재연결 | app-2 혼자 20 RPS(CPU 15%) | 30초 ✓ |
| E2 | app-1 응답 없음(패킷 차단) | 9,692건 중 5 (0.05%) | 처음 50~80초 묶임 → 고친 뒤 **약 18초** | 차단 해제 뒤 자동 복귀 | 30초 ✓(개선 후) |
| E3 | Redis 주 서버 강제 종료 | 0 | 처음엔 일부 메시지가 다른 서버 사용자에게 안 감 → 고친 뒤 698개 중 누락 **0** | Sentinel **8초** 이내 전환 | 30초 ✓ |
| E4b | MySQL 주 서버 강제 종료 → 수동 승격 | 9,442건 중 1,637 (장애 구간) | 장애 중 전달 0 | **약 92초**(규칙 발화 50초 + 승격 40초. Discord 기준이면 약 2분) | 15분 ✓ |

- **E2에서 고친 것:** CloudStack LB에는 헬스 체크가 없어 응답 없는 서버를 알아채지 못한다. 브라우저가 스스로 알아채야 하는데, heart-beat 20초 × 2.5배 = 감지 50초에, 응답 없는 서버로 보낸 닫기 요청을 기다리느라 더 늦었다. heart-beat 10초·25초 기준으로 줄이고, 닫기 응답을 기다리지 않고 바로 재연결하게 바꿨다. 브라우저 10개를 띄워 17.4~18.6초에 다른 서버로 붙는 것을 확인했다.
- **E3에서 고친 것:** 전환 중 약 10초 동안 Redis 발행이 실패해 메시지가 같은 서버 사용자에게만 갔고, Redis 최근 메시지 캐시에도 2~6개씩 빠진 채 남았다. "Redis는 캐시라 장애와 무관"이라는 요구사항 문서의 설명이 틀렸던 것이다. 최근 메시지를 MySQL에서 바로 읽고(캐시 제거), 발행에 실패한 방은 Redis가 돌아오면 `RESYNC` 신호를 보내 화면이 다시 불러오게 했다.
- **E4b에서 확인한 것:** MySQL 주 서버 장애는 조회까지 실패하는 **서비스 전체 중단**이다(상세 조회가 조회수를 쓰고 목록도 DB를 읽음). 비동기 복제라 장애 순간 커밋된 쓰기 1건(조회수 +1)을 잃었다. binlog를 풀어 내용을 직접 확인했다. RTO 92초에는 사람이 알림을 보고 움직이는 시간이 빠져 있다.

### 4.3 SLI·SLO 달성 여부

| SLO | 측정값 (설계 목표 부하) | 달성 |
|---|---|---|
| 조회 p95 ≤ 300ms | PC 65ms / 서버 44ms. 앱 서버 1대일 때 서버 41~44ms | ✓ |
| 쓰기 p95 ≤ 500ms | PC 71ms / 서버 53ms | ✓ |
| 채팅 전달 p95 ≤ 500ms | 65ms. 응답 없는 서버 장애 중에도 315ms | ✓ |
| 오류율 < 0.5% | 정상 0%, 앱 서버 장애 중 0.01~0.05% | ✓ |
| 가용성 99.5%/30일 | 30일 측정은 과제 기간 안에 할 수 없다. 대신 장애 시험의 중단 시간으로 예산을 계산 → 아래 | 30일 실측 불가. 장애 시험 기준 예산 안(새벽 장애 1회 약 62분 / 216분) |
| 앱 서버 RTO 30초 | 4.3초(종료), 약 18초(응답 없음) | ✓ |
| Redis RTO 30초 | 8초, 메시지 누락 0 | ✓ |
| MySQL RTO 15분 · RPO 수 초 | 92초(규칙 발화 직후 승격. Discord 기준 약 2분, 대응 시간 제외) · 쓰기 1건 | ✓ (낮 시간 전제) |
| 삭제 실수 RTO 60분 · RPO 15분 | 약 7분 · 0 | ✓ |

**가용성 예산으로 본 판단.** 한 달 허용 중단은 216분이다. 앱 서버·Redis 장애는 전체 중단을 만들지 않는다. 전체 중단은 MySQL 주 서버 장애뿐이고, 낮에는 92초 + 사람이 알림을 보고 움직이는 시간이다. 새벽이라 대응 시작에 60분이 걸려도 한 번에 약 62분, 한 달 3번까지 예산 안이다. 반대로 99.9%(43분)는 새벽 장애 한 번으로 깨진다. 1.2의 판단과 측정이 맞는다.

### 4.4 백업·복구와 RPO·RTO

> 근거: `evidence/backup-pitr-2026-12-05.md`, `evidence/failover-2026-12-05.md`(옛 주 서버 다시 만들기).

| 무엇 | 어디서 | 주기·보관 | 감시 |
|---|---|---|---|
| 전체 덤프 | db-2(복제 서버)에서 떠서 db-2에 저장 | 매일 04:00, 7일 | 26시간 성공 없으면 `BackupStale` |
| binlog | 주·복제 두 서버 | 3일 (덤프 주기보다 길게) | 복제 서버가 없어지면 `MySQLNoReplica` |
| 수동 사본 | `deploy.sh backup` → 노트북 + db-2, 체크섬 확인 | 필요할 때 | — |

**시점 복구 시험 (부하 중).** 운영 주 서버에서 시험 채팅방의 메시지 **246행을 실제로 지웠다.** 그동안 작성기가 0.5초마다 메시지를 보내며 서버가 매긴 id를 기록했다.
- 노트북 Docker에 임시 MySQL을 띄워 백업 + binlog를 실수 **직전** 트랜잭션까지 적용하고, 지워진 행만 `INSERT IGNORE`로 운영에 넣었다. 운영 DB는 마지막 단계에서만 건드린다.
- 삭제부터 복구 완료까지 **417초(약 7분)**. 보낸 메시지 589개를 id로 하나씩 대조해 **누락 0, 중복 0**. 삭제 뒤 들어온 345개도 그대로 남았다. 복구 중 HTTP 8,511건 실패 0.
- RTO에는 실수를 알아채는 시간이 빠져 있다. 데이터가 사라진 것은 알림으로 잡히지 않으므로, 목표 60분 중 남은 약 50분이 발견·판단에 쓸 수 있는 시간이다.

**옛 주 서버 다시 만들기.** E4b 뒤 잃은 쓰기가 남은 옛 주 서버를 그대로 복제로 붙이면 두 서버 데이터가 조용히 어긋난다. `db-rejoin`이 이것을 찾아 멈췄고, 새 주 서버의 백업으로 다시 만들었다(`db-rebuild`, **64초**, 옛 데이터 폴더는 이름만 바꿔 보존). 모든 테이블의 `CHECKSUM TABLE`이 같았다.

**전체 재생성 + 백업 복원 (12-07).** VM·네트워크를 모두 잃은 상황을 가정해 destroy 한 뒤 백업에서 되살렸다(3.3). **RTO 28분 52초**(승인 대기·작업 도구 문제를 빼면 약 18분), **데이터 손실 0**(테이블 8개 체크섬이 백업 전 기대값과 일치, 업로드 이미지 6개 복원). 복원 도구(`restore-full`)는 전체 덤프에서 앱 DB만 꺼내 넣고, 주 서버에 앱 테이블이 하나라도 있으면 멈춘다(운영 데이터 덮어쓰기 방지). 재생성 중 드러난 문제 3개와 복원 출력 캡처(`recreate-restore-verify.png`)는 3.3에 있다. 이 시험은 백업 직후라 RPO가 0이다. 실제 재해라면 RPO는 마지막 백업 시각(매일 04:00) 이후의 쓰기이고, 노트북 사본이 없으면 VPC와 함께 백업도 잃는다(아래).

**남는 위험:** 백업·binlog가 모두 같은 VPC 안(db-2)에 있다. DB 서버 두 대를 함께 잃으면 노트북의 수동 사본만 남는다. CloudStack 스냅샷은 과제 할당량 밖 저장 공간을 쓸 수 있어 쓰지 않았다.

---

## 5. 보안과 DevSecOps

### 5.1 접근 제어·최소 권한·네트워크 분리

| 층 | 통제 | 위치 |
|---|---|---|
| 네트워크 | web·data 서브넷 분리. DB(3306·6379·26379·2049)는 web 서브넷에서만. SSH는 VPN 출발지에서 app 서버로만, DB는 app-1을 거쳐 접속. 송신은 허용 목록 + 900번 deny-all, 앱 서버는 외부 https 불가(2.5 ACL 표) | `terraform/network.tf` |
| 서버 | SSH 키 로그인만(비밀번호·root 로그인 끔), fail2ban, 공인 22번 포워딩 없음(관리 포트 2201·2202) | `terraform/templates/cloud-init.yaml.tftpl` |
| DB 계정 | 앱 계정은 `groupbuy` DB만. 복제 계정은 `REPLICATION SLAVE` 권한만, data 서브넷 출발지만. 지표 수집 계정은 읽기 권한만, 서버 자신(127.0.0.1)에서만, 연결 3개 제한 | `config/deploy.sh`, `config/mysql/init/` |
| 컨테이너 | 앱은 root가 아닌 UID 999로 실행 | `app/backend/Dockerfile` |
| 관리 기능 | 지표·actuator를 관리 포트 8081로 분리해 data 서브넷(Prometheus)만 접근. LB는 8080만 전달. 운영 swagger 끔. 12-07 재생성 뒤 LB로 모두 404 확인 | `config/app/compose.yml`, ACL 규칙 33 |

관리 포트 분리는 외부 검토에서 "`/actuator/prometheus`가 LB로 VPN 사용자 누구에게나 보인다"는 지적을 받아 실측(200)으로 확인한 뒤 넣었다.

### 5.2 정적 분석과 조치

> 근거: `evidence/static-analysis/` (도구 출력을 고치지 않고 저장한 `.txt` + README). 최종 코드로 다시 돌린 결과는 `final/`(conftest는 12-07 재생성 직전, tflint·trivy·checkov·hadolint는 12-07 재생성 뒤 커밋 `5ebe2dd`).

| 도구 | 대상 | 결과 |
|---|---|---|
| conftest verify | 직접 만든 정책의 테스트(일부러 어긴 입력이 걸리는지) | 16/16 통과 |
| conftest test | 실제 plan JSON | 15/15 통과 |
| tflint | Terraform | 0건 |
| trivy config | Terraform, plan, Dockerfile | 0건 |
| checkov | Dockerfile, GitHub Actions, 시크릿, Terraform | Dockerfile 60/60, Actions 72/72, 시크릿 1건 예외 처리 |
| hadolint | Dockerfile | 2건 → 1건 조치, 1건 사유 남김 |

![그림 18. conftest: 정책 테스트 16/16, 최종 plan 15/15 (12-07 재생성 직전)](../evidence/captures/conftest.png)

![그림 19. tflint·trivy·checkov·hadolint: 최종 코드에서 tflint 0건, trivy 0건, checkov Dockerfile 60/60·Actions 72/72·시크릿 예외 1건(사유 주석), hadolint DL3025 1건(사유 주석). 출력 원본 final/03~06을 그대로 옮긴 화면](../evidence/captures/static-analysis-final.png)

**0건을 통과로 보지 않았다.** trivy·checkov의 Terraform 규칙은 AWS·Azure·GCP 자원용이라 `cloudstack_*` 자원은 검사하지 않는다. 0건은 "검사할 규칙이 없다"는 뜻이다. 그래서 이 과제에서 지켜야 할 것을 conftest 정책으로 직접 만들었다(5.3).

| 발견 | 도구 | 조치 |
|---|---|---|
| `/actuator/prometheus`·swagger가 LB로 노출 | 외부 검토 → 실측 | 관리 포트 8081 분리, 운영 swagger 끔, 정책 `[관리 포트 노출 금지]` + 테스트 2개 |
| 컨테이너 상태 확인 없음 (DS-0026) | trivy | `HEALTHCHECK` 추가 |
| web 서브넷 외부 https 허용, 송신 기본 거부 없음 | 시나리오 S4 | ACL 900 deny-all, web 443 제거, 정책 2개 |
| DL3066 사용자를 이름으로만 지정 | hadolint | 운영 컨테이너가 이미 999인 것을 확인하고 `USER 999:999`로 고정 |
| CKV_SECRET_6 (테스트 설정의 JWT 값) | checkov | **미조치.** H2 테스트 전용 고정값이고 운영 값과 다른 것을 해시로 확인(값은 출력 안 함). 파일에 `checkov:skip`과 사유 |
| DL3025 HEALTHCHECK 셸 형식 | hadolint | **미조치.** curl 실패 코드를 Docker 규약의 1로 바꾸려면 `\|\| exit 1`이 필요. Dockerfile에 사유 주석 |

처음에는 DL3066을 "숫자 UID로 바꾸면 업로드 폴더와 어긋난다"며 미조치로 적었다. 근거 없는 사유였고, 배포 스크립트를 다시 읽다가 발견해 고쳤다(8.3, ai-log #41).

### 5.3 Policy as Code·파이프라인

`terraform/policy/terraform.rego`가 plan JSON에서 막는 것. 규칙마다 위반 입력을 넣은 테스트가 `terraform_test.rego`에 있다(16개).

| 정책 | 막는 것 | 왜 |
|---|---|---|
| SSH 전체 공개 금지 · 기본 포트 노출 금지 | 22번을 0.0.0.0/0에 열기, 공인 22 → 22 포워딩 | 최소 개방 |
| DB 외부 노출 금지 | data 서브넷의 외부 인바운드 | 네트워크 분리 |
| 앱 서버 외부 https 금지 · 송신 기본 거부 누락 | web의 외부 443 송신, 서브넷 끝 deny-all 누락 | S4: DKU ACL은 송신을 기본으로 막지 않음 |
| 관리 포트 노출 금지 | 8081을 data 서브넷 밖에 열기, LB가 8081로 전달 | 지표·관리 기능 노출 |
| 예산 초과 · 허용되지 않은 VM 크기 · Custom 크기 누락 | vCPU 4 / 메모리 8GiB / 디스크 60GB 초과. 고정 오퍼링은 디스크 20GB로 계산 | 과제 할당량. 고정 오퍼링이 `root_disk_size`를 무시하는 것을 배포 때 발견 |
| SSH 키 필수 · expunge 필수 · 태그 누락 | 키 없는 VM, 삭제 후 디스크 잔류, `project`·`purpose`·`role` 태그 없음 | 운영 기본 |

**파이프라인** (`.github/workflows/ci.yml`, push·PR마다)

| job | 단계 | 실패 조건 |
|---|---|---|
| terraform | fmt → init → validate → tflint → trivy config → conftest verify | 하나라도 실패, trivy HIGH/CRITICAL |
| backend | `./gradlew build` (컴파일 + 테스트) | 테스트 실패 |
| secrets | gitleaks, **커밋 이력 전체** | 시크릿 발견 |

CI에는 apply 단계가 없다. 클라우드 API가 VPN 안에서만 열리고, apply는 사람이 plan을 확인한 뒤 노트북에서 한다. 실제 plan에 대한 `conftest test`도 그때 돌린다.

### 5.4 시크릿 관리와 라이선스

- **보관:** 운영 비밀 값은 노트북의 `config/.env.prod` 한 곳(gitignore, 첫 배포 때 무작위 생성)에 두고, 서버마다 필요한 값만 보낸다. CloudStack 키는 환경변수에서만 읽는다. `.env`·`*.tfvars`·`tfplan*`·`*.tfstate`는 커밋하지 않는다.
- **유출 방지:** gitleaks를 CI(이력 전체)와 커밋 전 훅 두 곳에서 돌린다. 기본 규칙에 없는 Discord 웹훅·healthchecks URL 규칙을 `.gitleaks.toml`에 더했다. 처음에는 이 형식을 잡는지 시험하지 않았는데, 외부 검토 지적을 가짜 URL로 시험해 못 잡는 것을 확인하고 고쳤다(ai-log #35).
- **교체:** `CONFIRM=<키> deploy.sh rotate-secret DB_PASSWORD|JWT_SECRET`. DB 비밀번호는 MySQL 이중 비밀번호로 **무중단**(부하 중 8,507건 실패 0), JWT는 모든 로그인이 무효가 된다(S4, 6.2).
- **라이선스:** `THIRD_PARTY.md`에 파일별 출처와 라이선스를 적었다. 팀 프로젝트에서 옮긴 코드는 본인 커밋만 가져오고 팀원 추가분은 지웠다. CloudStack provider는 nil 체크를 넣어 수정했으므로 Apache-2.0 4(b)에 따라 수정 사실을 고지하고 패치(`terraform/provider-patch/`)를 공개했다. 분석 도구(Hadolint, GPL-3.0)는 실행만 하고 배포물에 넣지 않는다.

---

## 6. 시나리오 대응

두 시나리오 모두 상황·목표 → 타임라인 → 개선 설계·전후 수치 → 포스트모템 순서로 적는다. 여기는 요약이고, 로그와 전체 타임라인은 `scenarios/`에 있다.

### 6.1 S1 장애: 새벽 MySQL 주 서버 정지

> 전체: `scenarios/S1-db-outage.md`. 재현 2026-12-05 02:07~02:16(장애·전환), 12:12~13:08(복구·개선), 12-06 15:04~15:15(개선 후 재현).

**상황과 목표.** 새벽 2시, 설계 목표 부하(20 RPS, WebSocket 300, 초당 메시지 약 2개)가 걸린 채 MySQL 주 서버 프로세스를 `docker kill` 한다. 바로 앞의 부하 없는 시험(E4 첫 시도)에서 db-1 → db-2로 승격해 두었기 때문에, 이때 주 서버는 **db-2**, 복제 서버는 db-1 이었다(`evidence/failover-2026-12-05.md` E4b). 관리자는 자고 있다가 알림을 받고 움직인다고 가정했다. 자동 전환은 없다(2.3).

| 목표 | 값 |
|---|---|
| 감지 | 2분 안에 Discord 알림 |
| RTO | 15분(낮 기준. 새벽은 사람이 깨는 시간이 더해짐) |
| RPO | 수 초(비동기 복제의 한계) |
| 이중화 회복 | 장애 뒤 다시 복제 서버가 있는 상태로 |

**타임라인 (요약).**

| 시각 | 경과 | 일어난 일 |
|---|---|---|
| 02:09:07 | 0:00 | 주 서버(db-2) MySQL 강제 종료. 3초 뒤 HTTP 첫 실패, 이후 모든 요청 실패 |
| 02:09:57 | +0:50 | **`MySQLDown` 규칙 발화**. 시험이라 발화 직후 `deploy.sh status` 확인 → `db-promote`(02:09:58). Discord 도착은 묶음 대기 30초 뒤인 02:10대(계산상 약 +1:20, 그림 20) |
| 02:10:39 | +1:32 | 승격 40초 만에 앱 두 대가 db-1로 준비. **HTTP 마지막 실패**, 3초 뒤 채팅 재개 |
| 02:16 무렵 | +7 | `db-rejoin`이 "옛 주 서버에만 있는 트랜잭션 1개"를 찾고 설계대로 멈춤 |
| 02:16~12:29 | 약 10시간 | **복제 서버가 없는 상태. 알림 없음** |
| 12:2x | — | binlog 해독: 잃은 쓰기는 글 1건의 조회수 +1(10→11). 다시 넣지 않음 |
| 12:29~12:30 | — | `db-rebuild` 64초, 두 서버 체크섬 일치. 이중화 회복 |
| 12-06 15:04:50 | — | 개선 후 재현: 복제 설정을 일부러 지움 |
| 12-06 15:10:42 | +5:52 | **Discord `MySQLNoReplica`** (사용자 수신 확인) |

**결과.** 알림 규칙 발화 50초, 서비스 복구 약 92초로 목표 안이었다. 92초는 **규칙 발화 직후 승격한 값**이다. Discord를 받고 움직였다면 도착(약 80초) + 승격 40초로 약 2분이고, 사람의 반응 시간은 여기에 더해진다. 그래도 목표(15분) 안이다. 그동안 서비스는 조회까지 **전체 중단**이었다(HTTP 9,442건 중 1,637건 실패). 잃은 쓰기는 1건이었다. 문제는 장애 자체보다 그 뒤였다. 이중화가 약 10시간 깨진 채 아무도 몰랐고, 그 사이 다시 장애가 났다면 승격할 서버가 없었다.

**개선 설계와 전후 수치.** Terraform은 바꾸지 않았다. 원인이 VM·네트워크가 아니라 DB 운영 절차와 감시에 있었기 때문이다(3.2의 경계).

| 지표 | 전 | 후 |
|---|---|---|
| 복제 서버 없음 → 알림 | 없음 (약 10시간 무알림) | **5분 52초** (`MySQLNoReplica`, 실제 재현) |
| 옛 주 서버 복구 | 수단 없음 | `db-rebuild` 64초, 체크섬 일치 |
| 떼어 둔 서버의 상태 표시 | "replica"로 잘못 표시, `deploy.sh db`가 어긋난 서버를 복제로 붙였을 것 | `detached`로 표시, 승격·배포 거부 |
| 잃은 쓰기 내용 | GTID만 앎 | binlog 해독으로 행 값까지 확인 |
| 실수로 지운 데이터 | 백업 없음 | 매일 백업 + 시점 복구 약 7분, 손실 0 (4.4) |

같은 카드의 앱 서버·Redis 장애도 재현해 고쳤다. 응답 없는 앱 서버에 묶이는 시간 50~80초 → 약 18초, Redis 전환 중 메시지 누락 → 0 이다(4.2).

**포스트모템.**
- **근본 원인 1. "없음"을 보는 알림이 없었다.** 복제 알림은 복제 스레드가 멈춘 **값**을 봤다. 복제 설정이 지워지면 지표 자체가 사라져 어떤 규칙도 참이 되지 않는다. 대시보드에서도 빈 구간이 '지연 0'과 구분되지 않았다(그림 22). → `absent()`로 지표가 없음을 보는 규칙을 더했고, 같은 원칙을 S4의 감시 장애 알림에도 썼다(9.2).
- **근본 원인 2. 도구가 상태를 둘로만 봤다.** 쓰기 가능이면 주, 아니면 복제로 판단해, 잃은 쓰기 때문에 떼어 둔 세 번째 상태가 없었다. → `detached` 상태와 위험 명령 차단.
- **근본 원인 3. 비동기 복제의 RPO.** 설계에서 받아들인 위험이 실제로 일어났다. 조회수라 영향이 작았지만 참여·주문이었다면 사용자에게 보이는 손실이다.
- **근본 원인 4. 조회도 주 서버를 읽는다.** 글 상세 조회가 조회수를 쓰므로 DB 주 서버 장애가 곧 전체 중단이 됐다.
- **잘한 점.** `db-rejoin`이 잃은 쓰기를 세고 멈추도록 미리 설계해, 어긋난 데이터가 복제로 퍼지지 않았다. 지우지 않고 보존해 잃은 쓰기의 내용을 나중에 확인했다. 재구축 도구는 운영에 쓰기 전에 로컬 MySQL 두 대로 먼저 시험했다.
- **남은 개선.** 반동기 복제(RPO 0, 대신 복제 서버 장애 때 쓰기가 느려짐), 조회수를 Redis로 모아 반영하고 조회는 복제 서버에서 읽기, 자동 전환(9.1).

![그림 20. 장애 당시 Discord: MySQLDown(대상 db-2의 mysqld exporter). 시작 02:09:56, 도착 02:10. 복구 메시지(해제 02:16:26)가 온 뒤로는 복제 서버가 없는데도 아무 알림이 없었다(약 10시간)](../evidence/captures/discord-s1-mysqldown.png)

![그림 21. MySQLNoReplica: 복제 지표가 사라진 구간(값 0이 아니라 absent), 노랑 pending → 초록 firing](../evidence/grafana/s1-no-replica-alert.png)

![그림 22. 대시보드 복제 지연: 같은 구간이 비어 있어 '지연 0'과 구분이 안 됨 (S1의 원래 문제)](../evidence/grafana/s1-replica-lag-gap.png)

![그림 23. Discord: MySQLNoReplica. 메시지 안의 시작 15:10:11·해제 15:11:11은 알림 자체의 시각, Discord 도착은 15:10:42·복구 메시지 15:15:47](../evidence/captures/discord-s1-no-replica.png)

- 서비스 영향 없음 화면(VM·앱 지표)은 부록 C 그림 31·32: `evidence/grafana/s1-no-service-impact-vm.png`, `s1-no-service-impact-app.png`.

### 6.2 S4 보안 사고: 비정상 외부 통신·시크릿 유출 의심

> 전체: `scenarios/S4-egress-secret-leak.md`. 재현 2026-12-05 14:14~15:40, 감시 보완 12-06, 오탐 집계 12-07.
> 실제 시크릿은 쓰지 않았다. 유출 값은 실행 때 만든 가짜 문자열이고, 목적지는 문서용 예약 주소(`203.0.113.10`, RFC 5737)라 어디에도 닿지 않는다. 시크릿 교체만 실제로 했다.

**상황과 목표.** 사용자 요청을 받는 앱 서버(LB 뒤)의 컨테이너 하나가 침해돼, 5초마다 환경변수(DB 비밀번호, JWT 서명 키 등)를 외부 https로 보낸다. 외부에서 이상한 연결이 나간다는 제보가 들어온다. 재현 전에 확인해 보니 앱 서버는 외부 https가 필요 없는데도 ACL이 열어 두었고, 나가는 통신을 보는 감시는 없었다.

| 목표 | 값 |
|---|---|
| 감지 | 사람의 제보 없이 2분 안에 알림 |
| 차단 | 앱 서버에서 외부 https와 허용 목록 밖 송신 불가. LB·SSH·apt·DNS·NTP는 유지 |
| 시크릿 교체 | DB 비밀번호·JWT 키를 부하 중 교체하고 사용자 영향을 수치로 |
| 재발 방지 | 같은 설정 실수를 정책과 커밋 전 검사로 막음 |

**타임라인 (요약).**

| 시각 | 일어난 일 |
|---|---|
| 14:15:16 | 모의 침해 시작. 3분간 21건이 밖으로 나감, **알림 0**. (5초 간격이지만 닿지 않는 목적지라 시도마다 4초 제한시간을 기다려 실제로는 약 9초에 1건) |
| 14:18:35 | (가정) 외부 제보 → tcpdump로 컨테이너 → `203.0.113.10:443` 확인 |
| 14:18:42 / 14:19:04 | 배포한 적 없는 컨테이너 특정(제보 후 7초) / 로그·설정 저장 뒤 격리(29초) |
| 14:21~14:25 | **DB 비밀번호 교체** 222초, 부하 중 HTTP 실패 0/8,507 |
| 14:28~14:29 | JWT 키 교체 76초. 이후 API 실패 55%가 끝까지 이어짐 |
| 14:34:06 | apply 1: web ACL에서 외부 443 허용 규칙 삭제 |
| 14:35:07 | **외부 https가 여전히 200.** 허용한 적 없는 853도 연결됨 → DKU ACL에 송신 기본 거부가 없음을 발견 |
| 15:06:18 | apply 2: web ACL 끝에 900번 '나머지 거부'. 외부 443·853 차단, 운영 경로 모두 정상 |
| 15:10:16 → 15:10:34 | 개선 후 모의 침해 재시작 → **`UnexpectedEgress` 18초** |
| 15:17~15:18 | 화면 수정(무효 토큰으로 무한 재연결 안 함) 뒤 JWT 재교체 61초, 약 45초 만에 오류 거의 0 |
| 15:31 | apply 3: data ACL에도 900번 거부. 알림 경로(Discord) 유지 확인 |
| 12-06 | 감시가 꺼지는 경우 알림(`EgressMonitorBroken`, Discord 5분 51초), 오탐 33회 원인(OS 기능) 제거 |
| 12-07 15:20 | 약 24.5시간 집계: `UnexpectedEgress` 오탐 0회 |

**개선 설계.** Terraform은 ACL만 바꿨다(plan 세 번 모두 `0 to add, 1 to change, 0 to destroy`).

```diff
   common_egress = [ ...VPC 내부, http 80, DNS, NTP... ]
-  { n = 111, proto = "tcp", port = "443", ... }   # 두 서브넷 공통 → data 서브넷만
+  data_https_egress = [{ n = 111, proto = "tcp", port = "443", ... }]
+  egress_deny_all   = [{ n = 900, proto = "all", cidrs = ["0.0.0.0/0"], action = "deny" }]
```

그 밖의 조치는 다섯 갈래다.
- **감지:** 앱 서버 iptables가 허용 목록 밖 새 연결을 세고, 30초마다 지표로 내보낸다. 1건이라도 늘면 `UnexpectedEgress`, 감시가 꺼지면 `EgressMonitorBroken`이 울린다.
- **교체 도구:** `deploy.sh rotate-secret`. DB는 MySQL 이중 비밀번호로 무중단이다. JWT는 모든 로그인이 무효가 되고, 그래서 유출된 토큰도 무효가 된다.
- **정책:** conftest 규칙 2개(앱 서버 외부 https 금지, 서브넷마다 송신 기본 거부 필수)와 위반 테스트 4개.
- **커밋 전 검사:** gitleaks 훅을 추가했다. 기본 규칙이 Discord·healthchecks URL을 못 잡는 것을 시험으로 확인해 규칙을 더했다.
- **오탐 제거:** 차단 뒤에도 외부로 시도하는 Ubuntu 기능(motd-news, fwupd 등)을 앱 서버에서 껐다.

**전후 수치.**

| 지표 | 전 | 후 |
|---|---|---|
| 외부 통신 감지 | 없음 (3분 21건, 알림 0) | 규칙 발화 **18초** (Discord 도착은 직접 재지 않음. 묶음 대기 30초를 더해 계산상 약 48초) |
| 앱 서버 → 외부 443·기타 포트 | 연결됨 | 차단 |
| DB 서버 → 허용 목록 밖 포트 | 연결됨 | 차단 (443은 알림용으로 유지) |
| DB 비밀번호 교체 | 수단 없음 | 222초, HTTP 실패 0/8,507 |
| JWT 교체 뒤 API 오류 | 끝까지 55% | 약 45초 뒤 거의 0, 전체 3.1% |
| JWT 교체 뒤 WebSocket 재접속 | 6분 63,226회 | 1,107회 |
| 감시가 꺼짐 | 알림 없음 | 5분 51초 |
| 오탐 | 약 23시간 33회 | **약 24.5시간 0회** |
| Discord·healthchecks URL 커밋 | CI도 못 잡음 | 훅·CI 모두 잡음 |

**포스트모템.**
- **근본 원인 1. 확인하지 않은 가정.** "허용 규칙만 쓰면 나머지 송신은 막힌다"고 설계했고, 배포 뒤 허용 목록 밖으로 나가 보는 시험을 한 번도 하지 않았다. 첫 apply는 실제로 아무 효과가 없었다.
- **근본 원인 2. 필요 이상으로 연 송신.** 공통 규칙을 쓰면서 앱 서버에 필요 없는 외부 https까지 열었다.
- **근본 원인 3. 나가는 것을 보는 감시가 없었다.** 감시는 들어오는 요청과 서버 상태만 봤다.
- **근본 원인 4. 교체 절차가 없었다.** 시크릿은 첫 배포 때 무작위로 만든 뒤 바꾸는 방법이 정해져 있지 않았다.
- **근본 원인 5. 토큰 무효를 고려하지 않은 화면.** 연결 거부를 일시 오류로만 다뤄, JWT 교체 뒤 옛 토큰으로 끝없이 재연결했다.
- **근본 원인 6. 검사 도구와 알림을 시험하지 않음.** gitleaks가 이 서비스의 시크릿 형식을 잡는지, 차단 뒤 평소에 막히는 접속이 있는지 미리 확인하지 않았다. 실제로 오탐이 하루 33회 나서 진짜 알림이 묻힐 수 있었다.
- **잘한 점.** "막혔을 것"을 믿지 않고 실제로 연결해 봐서 첫 apply의 무효를 바로 찾았다. ACL 변경마다 plan을 확인받고 apply 한 직후 운영 경로를 모두 시험했다. DB 비밀번호는 부하 중 실패 0으로 바꿨다.
- **남은 위험.** data 서브넷 443과 http 80, DNS 터널링, JWT 이중 키 없음, Redis 비밀번호 미교체(9.1).

![그림 24. UnexpectedEgress: 초록 app-1(모의 침해), 파랑 firing. 15:10 모의 침해 재시작 18초 뒤 규칙 발화](../evidence/grafana/s4-egress-alert.png)

![그림 25. 15:12~15:15 수신 4MB/s·디스크 증가 = 화면 수정 이미지 배포. 15:18~15:19 CPU 94~97% = 15:17:37 JWT 재교체 뒤 모든 사용자 재로그인 (남은 위험: JWT 이중 키)](../evidence/grafana/s4-cpu-network.png)

<div class="figrow figrow-s4">
<figure><img src="../evidence/captures/discord-s4-egress.png" alt="그림 26. Discord: UnexpectedEgress 발생(15:07, 차단 확인용 연결이 먼저 울린 무효 측정)과 모의 침해 알림 복구"><figcaption>그림 26. Discord: UnexpectedEgress 발생(15:07, 차단 확인용 연결이 먼저 울린 무효 측정)과 모의 침해 알림 복구</figcaption></figure>
<figure><img src="../evidence/captures/discord-s4-monitor-broken.png" alt="그림 27. Discord: 감시가 꺼졌을 때 EgressMonitorBroken 발생 → 복구"><figcaption>그림 27. Discord: 감시가 꺼졌을 때 EgressMonitorBroken 발생 → 복구</figcaption></figure>
</div>

---

## 7. 비용과 상용화

> 근거: `docs/COST.md`. 환율 1달러 = 1,400원(가정). AWS 단가는 2026-12-07 AWS 공식 Price List API(서울 리전)로 확인했다.

### 7.1 문제 선택과 차별점

- **왜 이 문제인가:** 1인 가구 비율이 높은 대학가·신도시에서 묶음 상품 나눠 사기는 이미 일어나고 있다. 다만 오픈채팅과 커뮤니티 글에 흩어져 있어, 누가 얼마를 내기로 했고 언제 마감인지 정리되지 않는다.
- **차별점:** 지금 쓰는 방법(오픈채팅 + 커뮤니티 글)은 모집 글과 대화방이 따로 있다. 이 서비스는 **공동구매 글과 참여자 단체 채팅방이 하나로 묶여** 있다. 참여하면 방에 자동으로 들어가고, 목표 금액·인원·마감이 글에 남는다. 범위를 동네(수지구) 하나로 좁혀 수령 약속을 잡기 쉽게 했다.
- **인프라와의 연결:** 거래가 마감 직전과 수령 약속 시간에 몰리고, 그 순간 멈추면 거래가 무산된다. 그래서 같은 할당량에서 처리량보다 가용성(앱 N+1, DB 복제, 알림)에 자원을 썼다(1.2).

### 7.2 비용 구조

**지금: 0원, 제약은 할당량.** DKU Solid Cloud는 학교가 제공해 청구액이 없다. 대신 승인 자원(vCPU 4 / 메모리 8GiB / 디스크 60GB)을 **100%** 쓰고 있고, 이 한도는 정책이 plan 단계에서 막는다(5.3). LB·공인 IP 2개(서비스용, 관리용)는 할당량 밖이다. 외부 서비스(Discord 웹훅, healthchecks.io 무료, GitHub Actions)도 0원이다.

**같은 구성을 AWS 서울로 옮기면 (월 730시간)**

| 항목 | 산정 | 월 비용 |
|---|---|---|
| EC2 4대 | t3.small × 4 (단가 $0.026/h) | $75.9 |
| EBS | gp3 15GB × 4 | $5.5 |
| ALB | 기본 요금 + LCU 약 1개 ($0.0225/h + $0.008/LCU-h) | 약 $22.3 |
| 공인 IPv4 | 4개: ALB(가용 영역 2곳 이상 필수) 2개 + NAT 1개 + 관리용 1개 ($0.005/h) | $14.6 |
| **NAT 게이트웨이** | 그대로 옮기면 필요: 앱 서버의 보안 업데이트(http), data 서브넷의 알림 송신(https) | 약 $43.4 |
| 데이터 전송, 백업(S3), 모니터링 | 월 4.5GB(무료 100GB 안), 덤프 1GB 미만, 직접 운영 | 약 $0.1 |
| **합계** | | **약 $162 ≈ 23만 원/월** |

- **사용자당:** DAU 1,000명 가정에서 1인당 월 약 **$0.16(230원)**, 가입자 1인당 약 45원.
- **비용의 거의 전부가 고정비다**(EC2 47%, NAT 27%, ALB·IP 23%). 사용자 수와 상관없이 나가므로 초기에는 1인당 비용이 크다.
- **숨은 비용:** NAT 게이트웨이가 합계의 27%로, 처음 계산에서 빠뜨리기 쉽다. t3.small은 vCPU 2개에 기준 성능 20%다. 부하 시험의 앱 CPU 약 30%는 1 vCPU 기준이라 t3.small에서는 약 15%로 기준 안이다. 다만 이를 넘는 부하가 오래 이어지면 CPU 크레딧 추가 요금(무제한 모드)이 붙는다. 관리 접속용 VPN(AWS Client VPN)은 월 $70 이상이다.
- **줄이는 방법:** NAT를 알림용 작은 프록시(월 약 $3)로, 관리용 공인 IP·VPN을 SSM Session Manager로 바꾸면 **약 $114(16만 원)**. 1년 약정이면 EC2를 약 30% 더 줄인다. Spot은 쓰지 않는다(DB 데이터 위험, 앱 2대뿐이라 한 대가 회수되면 N+1이 깨짐).

### 7.3 규모가 커질 때

측정상 145 RPS(피크 가정의 14배)까지 앱 CPU 35% 이하, DB CPU 36%였다. **요청 처리량 기준으로 10배까지는 VM을 늘리지 않아도 되고, 비용은 사용자 수에 비례하지 않는다.** DAU 1인당 비용은 월 약 $0.02로 내려간다.

| 10배일 때 | 먼저 부딪히는 한계 | 대응과 비용 |
|---|---|---|
| 데이터 연 2GB → 20GB | db 루트 디스크 15GB를 **1년 안에** 넘음 | 데이터 디스크 분리·증설. AWS에서는 작지만 DKU 할당량(60GB)은 추가 신청 필요 |
| WebSocket 300 → 3,000 | 앱 컨테이너 메모리(1,200MB). **3,000 연결은 측정하지 못함** | 메모리 큰 VM이면 EC2 비용 약 2배. 먼저 측정해야 할 항목 |
| 데이터 전송 월 45GB | 무료 100GB 안 | 0 |
| NAT·ALB | 송신은 업데이트·알림뿐, 연결 3,000 ≈ 1 LCU | 거의 그대로 |

10배를 넘으면 MySQL 주 서버 하나가 쓰기를 모두 받는 구조와 수동 승격이 먼저 문제가 된다. 그때는 관리형 DB(자동 전환)로 옮기는 비용과 99.9%로 올리는 가치를 함께 비교한다.

---

## 8. AI 활용

> 근거: `ai-log.md`(날짜별 맡긴 일·확인 방법, AI가 틀린 사례 43건), `CLAUDE.md`(AI에게 주는 프로젝트 지침).

### 8.1 범위와 방법

도구는 Claude Code(터미널에서 파일을 읽고 고치고 명령을 실행하는 에이전트)다. 코드·Terraform·배포 스크립트·시험 도구·문서 초안 대부분을 AI가 작성했고, 나는 **결정과 승인, 결과 확인**을 맡았다.

| 장치 | 내용 |
|---|---|
| 지침 파일 | `CLAUDE.md`에 과제 제약(할당량, 기존 VM 금지, 시크릿), 실제 배포에서 찾은 함정(MTU, provider 패치 등)을 적어 매 대화에 넣었다. 함정을 찾을 때마다 덧붙여 같은 실수가 다시 나오지 않게 했다 |
| 사람 승인 | `terraform apply`/`destroy`는 plan을 보고 한 건씩 승인. push·저장소 공개·병합, 운영 DB를 바꾸는 작업도 승인 뒤. 지금 운영 상태를 바꾸지 않는 확인 방법은 별도 문서(`.claude/skills/verify`) |
| 시크릿 차단 | 클라우드 키·DB 비밀번호·웹훅 주소는 AI 대화에 넣지 않았다. 키는 내가 환경변수로 넣고, 비밀 값은 서버로 보내기만 하고 출력하지 않게 했다 |
| 통과 조건 | Terraform fmt·validate·tflint·conftest, shellcheck, promtool, 백엔드 테스트, CI 전체 통과. 통과는 "필요조건"으로만 보고, 동작은 실측으로 확인 |

### 8.2 확인 방법

AI의 "됐습니다"를 그대로 믿지 않고, **결과를 다른 경로로 다시 재는 것**을 원칙으로 했다.

| 주장 | 확인 |
|---|---|
| 복구가 데이터를 잃지 않았다 | 작성기가 기록한 메시지 id 589개를 DB와 하나씩 대조, 두 서버 `CHECKSUM TABLE` 비교 |
| 병목을 고쳤다 | 같은 조건으로 다시 측정, PC 측과 서버 측 값을 나란히 |
| 장애에 버틴다 | 부하를 건 채 실제로 죽이고(kill, 패킷 차단) 브라우저 10개의 연결 상태와 화면을 기록 |
| 알림이 온다 | Prometheus 상태가 아니라 Discord 도착을 내가 직접 확인한 것만 "도착"으로 기록 |
| 차단된다 | 규칙을 적용한 뒤 실제로 연결을 시도 |
| 외부 검토 의견 | 내가 받아 온 검토도 AI에게 "그대로 따르지 말고 다시 검토하라"고 했다. 검토 제안(8081 대체 경로)이 수집 끊김을 남기는 것을 찾아 다른 방법(관리 포트를 서버 `.env`로)으로 고친 사례가 있다(ai-log #42) |

### 8.3 AI가 틀린 사례 분석

43건 중 대표 5건. 공통점은 **"코드가 맞는지"는 봤지만 "운영 환경에서 실제로 그렇게 되는지"는 보지 않았다**는 것이다.

| # | 무엇을 | 왜 틀렸나 | 어떻게 찾았나 · 고쳤나 |
|---|---|---|---|
| 31 | ACL에 송신 허용 목록만 쓰고 "나머지는 막힌다"고 가정, 443 허용을 지우는 plan을 차단 대책으로 제시 | DKU CloudStack ACL은 송신에 **기본 거부가 없다**. 설계 뒤 한 번도 막히는지 시험하지 않았다. plan·정책 검사는 모두 통과했다 | S4 개선 후 내가 직접 외부 연결을 시도하게 해 apply가 효과 없음을 발견 → 900번 deny-all과 정책 추가, apply 직후 차단 시험 |
| 43 | 앱 서버 2대가 업로드 이미지를 각자 로컬에 저장하게 배포 | 이관한 코드 주석이 공유 스토리지를 요구했는데 놓쳤다. 시험이 이미지를 LB로 여러 번 조회하지 않아 3일 동안 몰랐다 | 재생성용 백업을 만들다 두 서버의 파일이 다른 것을 보고 LB로 8번씩 조회 → `200 404 200 404…`. db-2 NFS 공유와 `UploadsNotShared` 알림 |
| 40·42 | 관리 포트를 8081로 옮기며 새 이미지만 로컬에서 시험. 첫 수정 뒤에도 일부 배포를 "해도 됨"이라고 런북에 씀 | 운영은 옛 이미지인데, 장애 대응 스크립트는 언제든 컨테이너를 다시 띄운다. "옛 이미지 + 새 설정" 조합을 보지 않았다. 두 번째는 증상만 막고 원인(이미지와 포트가 따로 바뀜)을 보지 않았다 | 외부 검토 지적 → 관리 포트를 이미지와 함께 바뀌는 `.env`로 옮김. 옛·새 이미지 × 8080·8081 네 조합을 로컬에서 띄워 확인 |
| 39 | 알림 시험에서 알림이 울린 지 1초 만에 복구하고 "5분 15초에 알림"이라고 보고 | Prometheus가 울린 것과 사용자가 받은 것을 섞었다. 묶음 대기(30초) 전에 해제돼 Discord로는 아무것도 가지 않았다 | 내가 "Discord에 안 왔다"고 알림 → 전송까지 기다려 다시 시험(5분 51초). 이후 "도착"은 내가 확인한 것만 기록 |
| 6 | trivy "0건"을 통과로 보려 함 | 범용 스캐너에 CloudStack 규칙이 없어 0건은 검사하지 않았다는 뜻이었다 | 규칙 목록을 확인 → 필요한 검사를 conftest 정책으로 직접 작성(5.3) |

**반복된 실수:** Python으로 파일을 고치며 `'\n'`이 실제 줄바꿈으로 들어간 실수가 세 번 나왔다(#14·#21·#37). 지침만으로는 막지 못해, 이스케이프가 있는 수정은 편집 도구로만 하고 수정 직후 문법 검사(`node --check`, shellcheck)를 돌리게 했다.

**배운 점:** AI는 빠르게 그럴듯한 설계와 통과하는 코드를 만든다. 틀린 사례 대부분은 정적 검사를 통과했다. 그래서 내가 할 일은 코드를 한 줄씩 읽는 것보다 **"실제로 막히는가 / 실제로 도착했는가 / 다른 조합에서도 되는가"를 묻고 재게 하는 것**이었다.

---

## 9. 회고와 남은 위험

### 9.1 남은 위험

알고 있지만 이번 범위(할당량 4 vCPU, 과제 기간)에서 고치지 않은 것이다. 위에서부터 서비스 영향이 큰 순서다.

| 위험 | 영향 | 지금의 대책 | 다음 단계 |
|---|---|---|---|
| MySQL 주 서버 승격이 수동 | 전체 서비스 중단. 낮 92초 + 사람이 움직이는 시간, 새벽이면 1시간 이상(1.2, 4.2) | 알림(규칙 발화 약 50초, Discord 약 80초) + 승격 도구 + 런북. 이 때문에 SLO를 99.5%로 잡음 | 자동 전환(Orchestrator 등). 승격 판단을 기계에 맡길 때의 split-brain 방지가 먼저 |
| db-2에 역할이 몰림 | db-2 하나가 죽으면 복제·모니터링·알림·백업·업로드 이미지 조회가 함께 멈춤. 글·채팅은 계속됨 | 알림 경로 장애는 바깥(healthchecks.io)이 알림(12-07 실제 동작). 이미지 마운트는 soft라 앱 요청이 멈춰 쌓이지 않음 | 모니터링·이미지 저장을 별도 자원(객체 저장소)으로. VM 1대가 더 필요 |
| 백업이 같은 VPC 안 | DB 서버 두 대를 함께 잃으면 노트북 수동 사본만 남음 | 수동 `deploy.sh backup`(노트북 + db-2, 체크섬 확인) | 매일 백업을 VPC 밖(객체 저장소)으로 자동 복사 |
| 채팅 피크 부하 미검증 | 피크 가정은 메시지 3개/초인데 시험에서 실제로 보낸 것은 약 2개/초 | 2개/초에서 전달 p95 65ms, 저장·전파 경로의 병목 없음 | 메시지 전송 간격을 고정해 3개/초 이상으로 다시 측정 |
| WebSocket 3,000 연결 미측정 | 10배 성장 때 앱 메모리가 먼저 막힐 수 있음(7.3) | 300 연결, 145 RPS까지는 측정으로 확인 | 부하 생성용 자원을 따로 두고 측정 |
| JWT 키 교체 때 재로그인 몰림 | 교체 직후 앱 CPU 100%, API p95 약 3초. 한 대씩 바꾸는 30초 동안 두 서버 키가 다름 | 교체 도구는 있음(S4). 화면이 무효 토큰으로 끝없이 재연결하지 않게 고침 | 새 키로 서명하고 옛 키도 일정 시간 인정하는 이중 키 검증 |
| 송신 제한의 빈틈 | data 서브넷의 외부 https(알림용)와 두 서브넷의 http 80(apt), DNS로는 여전히 나갈 수 있음. 외부 통신 감시는 앱 서버에만 있음 | 앱 서버는 외부 https 차단 + 허용 목록 밖 시도를 18초 안에 감지(Discord 계산상 약 48초) | 송신 프록시로 목적지를 좁히고, 내부 DNS 해석기로 질의 기록 |
| Redis 비밀번호 미교체 | 유출 가정 시크릿 4개 중 유일하게 교체하지 않았고 교체 절차도 없음 | Redis는 web 서브넷에서만 접근 가능(ACL) | Redis 2대·Sentinel 3개·복제 인증을 함께 바꾸는 절차 |
| HTTPS 없음 | 로그인 비밀번호와 JWT가 평문 HTTP로 오가, 같은 망에서 엿들으면 계정을 빼앗길 수 있음 | 서비스 주소는 학내 VPN 안에서만 열림 | 도메인·인증서를 붙여 LB에서 TLS 종료, HTTP는 HTTPS로 넘김 |
| LB 분배 쏠림 | WebSocket이 오래 유지돼 짧은 HTTP가 한 서버로 몰림(100:0) | 한 대가 100 RPS를 CPU 30%로 처리해 지금은 문제 아님 | 앱 서버가 늘면 HTTP와 WebSocket을 다른 LB 규칙으로 나누는 방안 검토 |

### 9.2 배운 것

**1. 운영 중인 서버에만 시험한 변경은 "다시 만들 수 있다"는 보장이 아니다.**
12-03 재생성 뒤에 넣은 변경 중 S4 송신 차단과 OS 기능 끄기는 이미 떠 있는 서버에 덧붙여 적용하고 그 서버에서만 시험했다. NFS 공유는 로컬 컨테이너에서만 시험했고(실패) 실제 서버에는 재생성 때 처음 올렸다. 빈 VM에서 처음부터 만들자 세 가지가 바로 실패했다(3.3).

| 문제 | 왜 미리 못 잡았나 |
|---|---|
| 앱 서버가 이미지를 못 받음 | **운영 서버에 쌓인 상태:** 송신을 막기 **전에** 받아 둔 이미지가 남아 있었다. 막은 뒤의 첫 설치는 한 번도 없었다 |
| 실행 중인 OS 기능을 못 멈춤 | **운영 서버에 쌓인 상태:** 시험한 서버에는 그 순간 실행 중인 기능이 없었다. 새 VM은 부팅 직후 타이머가 바로 실행한다 |
| NFS 설정 폴더 없음 | **실제와 다른 환경에서만 시험:** 로컬 컨테이너는 NFS 서버가 아예 뜨지 않아 이 단계까지 오지 못했다. 빈 Ubuntu 이미지의 기본 상태를 확인하지 않았다 |

앞의 두 개는 **운영 서버에 쌓여 있던 상태(받아 둔 이미지, 끝난 작업)가 결함을 가렸고**, 세 번째는 실제와 같은 빈 서버에서 한 번도 돌려 보지 않았다. 셋 다 "빈 VM에서 처음부터"를 시험하지 않은 것이 원인이다. 차단 같은 보안 변경은 특히 그렇다. 막기 전에 들어온 것은 계속 동작하므로, "막아도 서비스가 된다"는 확인은 막은 뒤 새로 만든 서버에서만 의미가 있다.
그래서 다음부터는 (1) 서버 상태를 바꾸는 변경은 빈 VM에서 처음부터 배포해 보고, (2) 차단 규칙을 넣으면 그 규칙 아래에서 첫 설치를 해 보며, (3) 전체 재생성을 마지막 한 번이 아니라 큰 변경마다 정기적으로 한다. 이번에는 제출 전 재생성에서 잡았지만, 실제 재해 때 처음 알았다면 RTO가 그만큼 늘었을 것이다.

**2. 값이 아니라 "없어진 것"을 감시해야 한다.**
S1에서 복제 서버가 떨어져 나간 약 10시간 동안 아무 알림이 없었다. 복제 설정이 지워지면 복제 지표 자체가 사라지는데, 알림은 "값이 0이면"으로 걸려 있었기 때문이다. 그래프로 보면 "지연 0"과 구분도 되지 않았다(6.1, 그림 22). 외부 통신 감시도 같았다. 감시 규칙이 떨어지면 카운터가 0에 머물러 조용히 무력화됐다. 그래서 `MySQLNoReplica`(복제 지표가 없음), `EgressMonitorBroken`(규칙·지표 갱신이 없음), `UploadsNotShared`(마운트 지표가 없음), healthchecks.io(생존 신호가 없음)처럼 **있어야 할 것이 없을 때** 울리는 알림을 따로 두었다. 12-07 재생성에서는 Prometheus와 Alertmanager 자체가 사라졌는데도 바깥에서 알림이 왔다.

**3. 가정은 직접 막아 보고, 측정 도구부터 재야 한다.**
"ACL에 허용 규칙만 쓰면 나머지 송신은 막힌다"는 설계 가정은 plan·정책 검사를 모두 통과했지만, 실제로 연결해 보니 DKU ACL에는 송신 기본 거부가 없었다(5.3, 8.3). 부하 테스트에서도 처음 나온 연결 실패는 서버가 아니라 Docker Desktop의 네트워크 경로 탓이었고, PC에서 잰 지연에는 VPN 구간이 섞여 있어 측정 때마다 크게 달랐다(4.1). 숫자를 믿기 전에 그 숫자를 만든 경로를 먼저 재고, 차단·복구 같은 주장은 실제로 막고 되살려 본 뒤에만 "된다"고 적었다.

---

## 부록

### 부록 A. 저장소 구조와 재현 방법

저장소: https://github.com/Bsbd0205/groupbuy-chat . 이 리포트의 모든 수치는 아래 파일과 명령으로 다시 만들 수 있다.

| 경로 | 내용 |
|---|---|
| `terraform/` | VPC·서브넷·ACL·LB·VM 4대(`network.tf`, `loadbalancer.tf`, `compute.tf`), 입력 검증(`variables.tf`), cloud-init(`templates/`) |
| `terraform/policy/` | Conftest 정책(`terraform.rego`)과 정책 테스트(`terraform_test.rego`) |
| `terraform/provider-patch/` | CloudStack provider 0.7.0 nil 검사 패치(diff)와 빌드 방법 |
| `config/deploy.sh` | 서비스 배포·운영 도구. `db`·`sentinel`·`app`·`status`·`db-promote`·`db-rejoin`·`db-rebuild`·`backup`·`restore-full`·`pitr*`·`rotate-secret` 등 |
| `config/{app,db-1,db-2,sentinel,redis,mysql}/` | 서버별 compose·설정 템플릿 |
| `config/monitoring/` | Prometheus 수집·알림 규칙(`rules.yml`), Alertmanager·Discord 템플릿, Grafana 대시보드 |
| `config/backup/`, `config/pitr.sh` | 매일 백업(systemd 타이머), 시점 복구 |
| `config/security/` | S4 외부 통신 감시(iptables 집계·지표), OS 기능 끄기 |
| `app/backend/`, `app/frontend/` | Spring Boot 백엔드, 바닐라 JS 화면(같은 주소로 제공) |
| `tests/` | 스모크(`e2e-smoke.mjs`), 화면 시나리오(`ui-e2e.mjs`), 부하(`load/k6-mixed.js`), 연결 한계(`load/conn-rate.py`) |
| `.github/workflows/ci.yml`, `.githooks/`, `.gitleaks.toml` | CI(fmt·validate·tflint·trivy·conftest·빌드·gitleaks), 커밋 전 시크릿 검사 |
| `docs/` | 요구사항·SLO(`REQUIREMENTS.md`), 비용(`COST.md`), 런북 3개, 이 리포트 |
| `scenarios/`, `evidence/` | 시나리오 S1·S4 상세, 측정·시험 기록(부록 B) |
| `ai-log.md`, `THIRD_PARTY.md` | AI 활용 기록, 코드 출처·라이선스 |

**재현 순서.** 학내 VPN에 연결한 노트북에서 한다. CloudStack 키는 환경변수(`CLOUDSTACK_API_KEY`, `CLOUDSTACK_SECRET_KEY`)로만 넣는다.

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

# 3) 확인: 스모크 테스트 12개, 부하 시험
node tests/e2e-smoke.mjs http://<LB 주소>
BASE=http://<LB 주소> RATE=20 k6 run tests/load/k6-mixed.js   # Docker 안에서 돌리지 않음(4.1)

# 백업에서 되살리기와 전체 재생성: docs/RUNBOOK-full-rebuild.md
# MySQL 주 서버 장애 대응: docs/RUNBOOK-mysql-failover.md
```

로컬에서 앱만 볼 때는 `.env.example`을 `.env`로 복사하고 `docker compose up -d --build`를 실행한 뒤 http://localhost:8080으로 접속한다.

### 부록 B. 증거 목록

공인 IP는 어느 파일에도 적지 않았다(S4의 외부 주소 203.0.113.10은 문서용 예약 주소). 캡처의 사설 IP와 계정명은 가렸다.

| 파일 | 내용 | 본문 |
|---|---|---|
| `evidence/load-baseline-2026-12-04.md` | 부하 생성 경로의 한계: LB가 요청마다 연결을 닫음, Docker 안 k6는 초당 40 연결부터 실패, PC·VPN의 한계 | 4.1 |
| `evidence/load-test-2026-12-04.md` | 20 RPS 부하 시험 개선 전후(목록 N+1, 커넥션 풀), 145 RPS 용량 시험, LB 분배 쏠림 | 4.1, 7.3 |
| `evidence/alerting-2026-12-04.md` | Prometheus → Alertmanager → Discord 알림 경로 시험 | 2.2 |
| `evidence/failover-2026-12-05.md` | 부하 중 장애 주입 E1(앱 종료)·E2(앱 응답 없음)·E3(Redis)·E4/E4b(MySQL) | 4.2, 6.1 |
| `evidence/backup-pitr-2026-12-05.md` | 매일 백업, 부하 중 삭제 실수 → 시점 복구 약 7분·손실 0 | 4.4 |
| `evidence/recreate-2026-12-03.md` | 첫 destroy → apply 재생성 656초와 드러난 문제 | 3.3 |
| `evidence/recreate-2026-12-07.md` | 최종 코드로 전체 재생성 + 백업 복원, RTO 28분 52초·손실 0, 단계별 시각 | 3.3, 4.4 |
| `evidence/static-analysis/` | conftest·trivy·checkov·hadolint 출력 원본과 조치 기록(README) | 5.2 |
| `evidence/static-analysis/final/` | 최종 코드 재실행 결과 01~06(conftest·trivy·checkov·hadolint·tflint)과 CI ci #42 단계별 결과(07) | 5.2 |
| `evidence/captures/`, `evidence/grafana/` | 리포트 캡처 원본과 설명(각 폴더 README) | 그림 5~32 |
| `scenarios/S1-db-outage.md` | S1 상세: 재현 명령, 초 단위 타임라인, 포스트모템 | 6.1 |
| `scenarios/S4-egress-secret-leak.md` | S4 상세: 모의 침해, 감지·차단·시크릿 교체 타임라인 | 6.2 |
| `docs/REQUIREMENTS.md`, `docs/COST.md` | 요구사항·SLO와 측정값, 비용 산정과 출처 | 1장, 7장 |
| `docs/RUNBOOK-*.md` | MySQL 장애 전환, 전체 재생성, 관리 포트 전환 절차 | 3.3, 6.1 |
| `ai-log.md` | AI에게 맡긴 일, 틀린 부분, 확인 방법 | 8장 |

### 부록 C. 캡처

본문 쪽수 밖에 두는 캡처다. 전체 목록과 설명은 각 폴더의 README에 있다(`evidence/captures/`, `evidence/grafana/`).

<div class="figgroup">
<figure><img src="../evidence/captures/ui-2-new.png" alt="그림 28. 글 작성 화면"><figcaption>그림 28. 글 작성 화면</figcaption></figure>
<div class="figrow">
<figure><img src="../evidence/captures/ui-7-mobile.png" alt="그림 29. 모바일 화면"><figcaption>그림 29. 모바일 화면</figcaption></figure>
<figure><img src="../evidence/captures/prometheus-alerts.png" alt="그림 30. 재생성 뒤 알림 규칙 7개 그룹, Watchdog만 firing(정상)"><figcaption>그림 30. 재생성 뒤 알림 규칙 7개 그룹, Watchdog만 firing(정상)</figcaption></figure>
</div>
</div>

![그림 31. S1 복제 끊김 동안 VM 지표: 평소 수준](../evidence/grafana/s1-no-service-impact-vm.png)

![그림 32. S1 복제 끊김 동안 앱 지표: 커넥션 풀 대기 0](../evidence/grafana/s1-no-service-impact-app.png)

