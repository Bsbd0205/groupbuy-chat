# 정적 분석 결과와 조치 (2026-12-06)

> **상태:** 아래 표는 1차 기록(12-06). 최종 코드로 다시 돌린 출력은 `final/` 에 있다: conftest(12-07 재생성 직전, `01`·`02`),
> trivy·checkov·hadolint(12-07 재생성 뒤 커밋 `5ebe2dd`, `03`~`05`, 결과는 1차와 같음). 빌드 산출물 `app/backend/build/`(gitignore)는 검사에서 뺐다:
> 테스트 설정 파일의 복사본이 들어 있어 checkov 가 같은 테스트 JWT 값을 한 번 더 잡는다. 캡처는 `evidence/captures/static-analysis-final.png`.
> CI 최종 실행(ci #42, 커밋 `070f98f`)의 작업·단계별 결과는 `final/07-ci-run-42.txt`(GitHub API 출력).
> 이 폴더의 `.txt` 는 도구 출력을 고치지 않고 그대로 저장한 것이다.

## 실행한 도구

| 파일 | 도구 | 대상 | 결과 |
|---|---|---|---|
| `01-conftest-verify.txt` | conftest verify | 직접 만든 정책(`terraform/policy/`)의 테스트: 일부러 규칙을 어긴 입력이 걸리는지 | 16/16 통과 |
| `02-conftest-plan.txt` | conftest test | **실제 plan JSON** 2개: 운영과 같은 상태(No changes), phase 1(관리 포트 규칙 추가) | 각 15/15 통과 |
| `03-trivy-config.txt` | trivy config | Terraform 코드, plan, Dockerfile | 0건 |
| `04-checkov.txt` | checkov | Dockerfile, GitHub Actions, 시크릿, Terraform | Dockerfile 60/60, Actions 72/72, 시크릿 1건 예외 처리 |
| `05-hadolint.txt` | hadolint | `app/backend/Dockerfile` | 2건 → 1건 조치, 1건 미조치(사유 아래) |
| (CI) | tflint, trivy, conftest verify, gitleaks(이력 전체) | 커밋마다 `.github/workflows/ci.yml` | 매 커밋 통과 (GitHub Actions 기록) |

## 범용 스캐너가 0건인 이유와 직접 정책

trivy·checkov 의 Terraform 규칙은 AWS·Azure·GCP 자원용이라 CloudStack 자원(`cloudstack_*`)은 검사하지 않는다.
0건은 "문제가 없다"가 아니라 "검사할 규칙이 없다"는 뜻이다. 그래서 이 과제에서 지켜야 할 것을 conftest 정책으로 직접 만들었다.

| 정책 | 막는 것 | 근거 |
|---|---|---|
| SSH 전체 공개 금지 · 기본 포트 노출 금지 | 22번을 0.0.0.0/0 에, 공인 22 → 22 포워딩 | 최소 개방 |
| DB 외부 노출 금지 | data 서브넷에 0.0.0.0/0 인바운드 | 네트워크 분리 |
| 앱 서버 외부 https 금지 · 송신 기본 거부 누락 | web 서브넷의 외부 443 송신, 서브넷 끝의 deny-all 누락 | 시나리오 S4 (DKU ACL 은 송신을 기본으로 막지 않음) |
| 관리 포트 노출 금지 | 8081 을 data 서브넷 밖에 열거나 LB 가 8081 로 전달 | 외부 검토: `/actuator/prometheus` 가 LB 로 보였음 |
| 예산 | vCPU 4 / 메모리 8GiB / 디스크 60GB 초과 | 과제 할당량 |
| SSH 키 필수 · expunge 필수 · 필수 태그 | 비밀번호 로그인, 삭제 후 디스크 잔류 | 운영 기본 |

## 조치한 것

| 발견 | 도구 | 조치 |
|---|---|---|
| `/actuator/prometheus`·swagger 가 LB 로 노출 (실측 200) | 외부 검토 → 정책 추가 | 관리 포트 8081 분리, 운영 swagger 끔, 정책 `[관리 포트 노출 금지]` + 테스트 2개. 운영 전환은 런북 순서대로 |
| 컨테이너 상태 확인 없음 (DS-0026) | trivy (이전 단계) | `HEALTHCHECK` 추가 |
| web 서브넷 외부 https 허용, 송신 기본 거부 없음 | 시나리오 S4 → 정책 추가 | ACL 규칙 900 deny-all, web 의 443 제거 |
| DL3066 사용자를 이름(`app`)으로만 지정 | hadolint | UID·GID 999 고정, `USER 999:999`. 운영 컨테이너가 이미 999 로 돌고 업로드 폴더도 999:999 인 것을 확인한 뒤 바꿈(동작 변화 없음, 번호가 바뀔 위험만 없앰) |

## 조치하지 않은 것과 사유

| 발견 | 도구 | 사유 |
|---|---|---|
| CKV_SECRET_6 `app/backend/src/test/resources/application-test.yml` | checkov | 테스트(H2) 전용 고정값이다. 운영 `JWT_SECRET` 과 다른 것을 해시로 확인했다(값은 출력하지 않음). 운영 값은 `.env.prod`(커밋 금지)에서만 주입한다. 파일에 `checkov:skip` 주석과 사유를 남겨, 이번 실행부터 Skipped 1 로 나온다 |
| DL3025 `HEALTHCHECK` 를 셸 형식으로 씀 | hadolint | curl 의 실패 코드(7, 22 등)를 Docker 규약의 1 로 바꾸려면 셸의 `\|\| exit 1` 이 필요하다. Dockerfile 에 사유 주석 |
