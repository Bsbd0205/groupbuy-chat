# THIRD_PARTY — 출처와 라이선스

## 1. 코드 출처: 팀 프로젝트에서 본인 담당 부분 이관

이 저장소의 애플리케이션 코드 중 **채팅·공동구매 기능은 본인(GitHub: `Bsbd0205`)이 팀 프로젝트에서 직접 작성한 코드**를 옮겨 온 것입니다.
담당 강사님께 "각자 맡은 부분을 떼어 개인 포트폴리오/과제로 사용해도 된다"는 허락을 받았습니다.

| 항목 | 내용 |
|---|---|
| 원본 저장소 (백엔드) | https://github.com/prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_BE (`develop` 브랜치) |
| 원본 저장소 (프론트엔드) | https://github.com/prgrms-aibe-devcourse/AIBE3_FinalProject_Team5_FE — **코드 미사용**, 프론트엔드는 이 과제에서 새로 작성 |
| 기준 커밋 | `cf31745` (2025-12-16) |
| 원본 라이선스 | 명시된 라이선스 없음 (팀 내부 프로젝트) |
| 본인 담당 | 실시간 채팅(STOMP WebSocket), 채팅 메시지 Redis 캐시, 소모임/공동구매 채팅방, 공동구매 모집 게시판 |

### 1-1. 원본에서 가져온 파일 (본인 작성)

`git log` 로 작성자를 확인했으며, 아래 파일은 본인 커밋으로 작성되었습니다.
패키지명만 `com.team_5_back_repository.project` → `com.groupbuychat` 로 바꿨습니다.

| 경로 (`app/backend/src/main/java/com/groupbuychat/`) | 내용 | 변경 사항 |
|---|---|---|
| `domain/chatroom/**` (21개 파일) | 채팅방·메시지·참여자·강퇴, WebSocket 메시지 처리, Redis 최근 메시지 캐시 | 패키지명 변경, 아래 1-2의 팀원 추가분 삭제 |
| `domain/groupbuying/**` (13개 파일) | 공동구매 게시글·참여·검색·상태 관리 | 패키지명 변경, 아래 1-2의 팀원 추가분 삭제 |
| `global/config/WebSocketConfig.java` | STOMP 엔드포인트, CONNECT 시 JWT 인증 | 허용 Origin 을 하드코딩된 팀 도메인 → 환경변수(`CORS_ALLOWED_ORIGINS`)로 변경 |
| `global/config/RedisConfig.java` | RedisTemplate JSON 직렬화 설정 | 변경 없음 (비밀번호 설정 부분은 팀원 `SeokHwan13` 커밋) |

### 1-2. 삭제한 팀원 코드

원본의 본인 파일에 팀원(`SeokHwan13`)이 추가한 **마이페이지 조회 기능**(`GroupChatDto`, `GroupBuyDto` 쿼리 및 서비스 메서드 4개)은 마이페이지가 이 과제 범위가 아니어서 삭제했습니다.

### 1-3. 원본을 쓰지 않고 새로 작성한 부분

다음은 원본에서 팀원이 담당했던 영역이라, 원본 코드를 쓰지 않고 이 과제에 필요한 최소 기능만 **새로 작성**했습니다.

| 경로 | 내용 | 원본과의 차이 |
|---|---|---|
| `domain/member/**` | 회원가입·로그인·JWT 발급 | 원본의 카카오 OAuth, 이메일 인증, 지역, 프로필 이미지 제외 |
| `global/security/**` | JWT 인증 필터, 보안 설정, `Rq`(현재 사용자 조회) | 경로별 인가 규칙을 SecurityConfig 로 정리 |
| `global/storage/**` | 이미지 업로드 | 원본은 AWS S3 사용 → 클라우드 키 없이 동작하도록 디렉터리 저장 방식으로 교체 |
| `global/exception`, `global/rsData`, `global/jpa` | 공통 예외 처리, 응답 형식, 생성/수정 시각 | 단순화 |
| `app/frontend/` | 프론트엔드 | 새로 작성 (원본 FE 코드 미사용) |
| `terraform/`, `docker-compose.yml`, `Dockerfile` 등 | 인프라 코드 | 새로 작성 (원본 `infra/` 미사용) |

## 2. 사용한 오픈소스

| 이름 | 버전 | 라이선스 | 출처 |
|---|---|---|---|
| Spring Boot (web, websocket, data-jpa, data-redis, security, validation, actuator) | 3.5.7 | Apache-2.0 | https://spring.io/projects/spring-boot |
| Gradle Wrapper | 8.14.3 | Apache-2.0 | https://gradle.org |
| JJWT (jjwt-api / impl / jackson) | 0.12.6 | Apache-2.0 | https://github.com/jwtk/jjwt |
| springdoc-openapi | 2.8.8 | Apache-2.0 | https://springdoc.org |
| Micrometer Prometheus Registry | Spring Boot BOM 관리 | Apache-2.0 | https://micrometer.io |
| Lombok | Spring Boot BOM 관리 | MIT | https://projectlombok.org |
| MySQL Connector/J | Spring Boot BOM 관리 | GPL-2.0 with Universal FOSS Exception | https://github.com/mysql/mysql-connector-j |
| H2 Database (로컬/테스트 전용) | Spring Boot BOM 관리 | MPL-2.0 / EPL-1.0 | https://h2database.com |
| MySQL Server (컨테이너 이미지) | 8.4 | GPL-2.0 | https://hub.docker.com/_/mysql |
| Redis (컨테이너 이미지 `redis:7-alpine`) | 7.4.x (2026-12 기준 7.4.12) | RSALv2 / SSPLv1 이중 라이선스 (7.4 부터. 7.2 까지는 BSD-3-Clause) | https://hub.docker.com/_/redis |
| Eclipse Temurin JRE (컨테이너 이미지) | 21 | GPL-2.0 with Classpath Exception | https://adoptium.net |

> MySQL Connector/J 는 FOSS Exception 이 있어 이 프로젝트처럼 라이브러리로 링크해 사용하는 것은 문제가 없습니다. MySQL·Redis 서버는 별도 프로세스로 실행만 하며 소스를 수정·재배포하지 않습니다.
> Redis 7.4 의 RSALv2·SSPLv1 은 Redis 자체를 남에게 관리형 서비스로 제공하는 것을 제한한다. 이 프로젝트는 Redis 를 자기 서비스의 내부 구성요소(채팅 전달·접속자 집합)로만 쓰고 Redis 를 서비스로 제공하지 않으므로 사용 조건 안이다. 조건이 없는 라이선스가 필요해지면 `redis:7.2-alpine`(BSD) 이나 Valkey(BSD) 로 바꿀 수 있다.

### 모니터링·운영 (컨테이너 이미지로 실행만, 소스 수정·재배포 없음)

| 이름 | 버전 | 라이선스 | 출처 |
|---|---|---|---|
| Prometheus | v3.5.0 | Apache-2.0 | https://github.com/prometheus/prometheus |
| Alertmanager | v0.28.1 | Apache-2.0 | https://github.com/prometheus/alertmanager |
| Grafana | 12.1.1 | AGPL-3.0 | https://github.com/grafana/grafana |
| mysqld_exporter | v0.17.2 | Apache-2.0 | https://github.com/prometheus/mysqld_exporter |
| redis_exporter | v1.67.0 | MIT | https://github.com/oliver006/redis_exporter |
| node_exporter (Ubuntu 패키지 `prometheus-node-exporter`) | 배포판 기본 | Apache-2.0 | https://github.com/prometheus/node_exporter |
| Percona Server for MySQL (시점 복구용, 노트북에서만 실행) | 8.4 | GPL-2.0 | https://hub.docker.com/r/percona/percona-server |
| k6 (부하 테스트 도구) | v1.3.0 | AGPL-3.0 | https://github.com/grafana/k6 |
| Mermaid CLI·pandoc (리포트 그림·PDF 변환) | latest | MIT / GPL-2.0 | https://github.com/mermaid-js/mermaid-cli, https://pandoc.org |

> Grafana·k6 의 AGPL-3.0 은 **수정한 프로그램을 네트워크로 남에게 제공할 때** 소스 공개를 요구한다. 이 프로젝트는 둘 다 수정하지 않았고, Grafana 는 운영자만 SSH 터널로 접속하며(사용자에게 제공하지 않음), k6 는 노트북에서 실행만 한다. 대시보드 정의(`config/monitoring/grafana/dashboards/*.json`)는 이 프로젝트에서 새로 작성했다.

### 인프라·검사 도구 (실행에 사용, 소스 미포함)

| 이름 | 버전 | 라이선스 | 출처 |
|---|---|---|---|
| Terraform | 1.17.2 | BUSL-1.1 (사용만 함, 재배포·경쟁 서비스 아님) | https://www.terraform.io |
| Terraform CloudStack Provider | 0.7.0 (**수정함**) | Apache-2.0 | https://github.com/apache/cloudstack-terraform-provider |
| Conftest / Open Policy Agent | latest | Apache-2.0 | https://www.conftest.dev |
| Trivy | latest | Apache-2.0 | https://github.com/aquasecurity/trivy |
| TFLint | latest | MPL-2.0 | https://github.com/terraform-linters/tflint |
| Gitleaks | latest | MIT | https://github.com/gitleaks/gitleaks |
| Checkov | latest | Apache-2.0 | https://github.com/bridgecrewio/checkov |
| Hadolint | latest | GPL-3.0 (도구로 실행만 함, 재배포 안 함) | https://github.com/hadolint/hadolint |
| Playwright (UI 테스트) | 1.56.0 | Apache-2.0 | https://playwright.dev |
| Ubuntu 24.04 (VM 이미지), docker.io, prometheus-node-exporter, fail2ban, chrony (cloud-init 으로 설치) | 배포판 기본 | 각 패키지 라이선스 (GPL·Apache 등) | Ubuntu 공식 저장소 |

> **CloudStack Provider 수정 고지 (Apache-2.0 4(b)):** `resource_cloudstack_loadbalancer_rule.go` 의 두 곳에 nil 검사를 추가했다(DKU 에서 막힌 `listAutoScaleVmGroups` 오류 때 nil 포인터로 죽는 문제).
> 변경 내용 전체는 `terraform/provider-patch/listautoscale-nil-check.diff` 이고, 빌드 방법은 같은 폴더 README 에 있다. 이 레포는 패치(diff)만 담고 수정한 바이너리는 배포하지 않는다. 원본의 저작권·라이선스 고지는 바꾸지 않았다.

프론트엔드는 외부 라이브러리 없이 직접 작성했습니다 (STOMP 클라이언트 포함).
