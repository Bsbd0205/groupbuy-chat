# cloudstack provider 0.7.0 패치 (DKU 전용 예외)

## 왜 필요한가
provider `cloudstack/cloudstack` 0.7.0 은 LB 규칙을 읽거나 바꿀 때 `listAutoScaleVmGroups` 를 호출한다.
DKU Solid Cloud 계정에서는 이 API 가 막혀 있어 오류가 나는데, provider 가 오류를 로그로만 남기고
결과(nil)를 그대로 써서 **nil 포인터로 죽는다** (`terraform plan`·`apply` 가 LB 규칙에서 중단).
upstream(apache/cloudstack-terraform-provider)에는 2026-12 기준 수정이 없어, 오류일 때 자동 확장 검사를
건너뛰는 nil 체크 2줄만 넣어 직접 빌드했다. 동작은 자동 확장 그룹을 쓰지 않는 한 원본과 같다(이 과제는 쓰지 않음).

패치: [`listautoscale-nil-check.diff`](listautoscale-nil-check.diff) — `resource_cloudstack_loadbalancer_rule.go` 의 Read·Update 두 곳.

## 빌드 (Windows 기준, Go 1.2x)
```bash
git clone --depth 1 --branch v0.7.0 https://github.com/apache/cloudstack-terraform-provider.git tfprov
cd tfprov
git apply ../listautoscale-nil-check.diff
go build -trimpath -o ~/.terraform-dev/cloudstack/terraform-provider-cloudstack.exe
```

## 사용
`~/.terraform-dev/dev.tfrc`:
```hcl
provider_installation {
  dev_overrides {
    "cloudstack/cloudstack" = "C:/Users/<사용자>/.terraform-dev/cloudstack"
  }
  direct {}
}
```
```bash
export TF_CLI_CONFIG_FILE=~/.terraform-dev/dev.tfrc
terraform plan    # dev_overrides 경고가 나오면 패치 빌드를 쓰는 것
```
`dev_overrides` 를 쓰면 `terraform init` 없이 바로 plan/apply 한다.
CI 는 `fmt`·`validate`·정책 검사만 하고 LB 를 읽지 않으므로 레지스트리의 원본 0.7.0 을 쓴다.
