# Policy as Code — terraform plan(JSON)을 검사하는 직접 정한 규칙
#   terraform plan -out tfplan && terraform show -json tfplan > tfplan.json
#   conftest test tfplan.json -p policy
#
# Trivy 등 범용 스캐너에는 CloudStack 전용 규칙이 없어서, 이 과제에서 지켜야 할 것을 직접 코드로 정의합니다.
package main

import rego.v1

# CloudStack 서비스 오퍼링별 자원 (DKU Solid Cloud 기준)
offerings := {
	"Small": {"cpu": 1, "mem": 2048},
	"Medium": {"cpu": 2, "mem": 4096},
	"Large": {"cpu": 4, "mem": 8192},
	"XLarge": {"cpu": 8, "mem": 16384},
}

# 과제용으로 추가 신청한 자원만 사용 (기존 실습 VM·할당량은 건드리지 않음)
budget := {"cpu": 4, "mem": 8192, "disk_gb": 60}

required_tags := {"project", "purpose", "role"}

# 생성·변경되는 자원만 검사 (삭제 예정 자원은 제외)
changes(type) := [rc |
	some rc in input.resource_changes
	rc.type == type
	not "delete" in rc.change.actions
]

instances := changes("cloudstack_instance")

# ---------- 규칙 1: SSH(22)를 전체 인터넷에 열지 않기 ----------
deny contains msg if {
	some rc in changes("cloudstack_network_acl_ruleset")
	some rule in rc.change.after.rule
	rule.traffic_type == "ingress"
	rule.port == "22"
	"0.0.0.0/0" in rule.cidr_list
	msg := sprintf("[SSH 전체 공개 금지] %s 규칙 %d: 22번 포트를 0.0.0.0/0 에 열 수 없습니다", [rc.address, rule.rule_number])
}

deny contains msg if {
	some rc in changes("cloudstack_port_forward")
	some f in rc.change.after.forward
	f.private_port == 22
	f.public_port == 22
	msg := sprintf("[SSH 기본 포트 노출 금지] %s: 공인 22번 → 22번 포워딩은 쓰지 말고 다른 공인 포트를 사용하세요", [rc.address])
}

# ---------- 규칙 2: data 서브넷은 외부(0.0.0.0/0)에서 들어오는 트래픽 금지 ----------
deny contains msg if {
	some rc in changes("cloudstack_network_acl_ruleset")
	contains(rc.address, "\"data\"")
	some rule in rc.change.after.rule
	rule.traffic_type == "ingress"
	"0.0.0.0/0" in rule.cidr_list
	msg := sprintf("[DB 외부 노출 금지] %s 규칙 %d: data 서브넷에 0.0.0.0/0 인바운드 허용", [rc.address, rule.rule_number])
}

# ---------- 규칙 2-1: web 서브넷(앱 서버)은 외부 https 로 나가지 않기 (시나리오 S4) ----------
# 인터넷에 노출된 앱 서버가 침해되면 https 로 시크릿·데이터를 빼낼 수 있음. 앱 서버는 외부 https 가 필요 없다
deny contains msg if {
	some rc in changes("cloudstack_network_acl_ruleset")
	contains(rc.address, "\"web\"")
	some rule in rc.change.after.rule
	rule.traffic_type == "egress"
	object.get(rule, "action", "allow") == "allow"
	rule.protocol in {"tcp", "all"}
	egress_covers_443(rule)
	some cidr in rule.cidr_list
	not private_cidr(cidr)
	msg := sprintf("[앱 서버 외부 https 금지] %s 규칙 %d: web 서브넷에서 %s 로 443 송신 허용", [rc.address, rule.rule_number, cidr])
}

# ---------- 규칙 2-2: 앱 관리 포트(actuator 8081)는 data 서브넷(Prometheus)에만 ----------
# 관리 포트에는 내부 지표(/actuator/prometheus)가 있어, LB 로 전달하거나 data 서브넷 밖에 열면 내부 정보가 노출됨
mgmt_port := "8081"

deny contains msg if {
	some rc in changes("cloudstack_network_acl_ruleset")
	some rule in rc.change.after.rule
	rule.traffic_type == "ingress"
	object.get(rule, "action", "allow") == "allow"
	rule.port == mgmt_port
	some cidr in rule.cidr_list
	cidr != object.get(input, ["variables", "data_cidr", "value"], "")
	msg := sprintf("[관리 포트 노출 금지] %s 규칙 %d: 관리 포트 %s 를 data 서브넷이 아닌 %s 에 열 수 없습니다", [rc.address, rule.rule_number, mgmt_port, cidr])
}

deny contains msg if {
	some rc in changes("cloudstack_loadbalancer_rule")
	format_int(rc.change.after.private_port, 10) == mgmt_port
	msg := sprintf("[관리 포트 노출 금지] %s: LB 가 관리 포트 %s 로 전달하면 누구나 내부 지표를 볼 수 있습니다", [rc.address, mgmt_port])
}

# CloudStack ACL 은 허용 목록 밖 송신을 기본으로 막지 않으므로, 모든 서브넷에 '나머지 송신 거부' 규칙이 있어야 함
deny contains msg if {
	some rc in changes("cloudstack_network_acl_ruleset")
	not has_egress_deny_all(rc.change.after.rule)
	msg := sprintf("[송신 기본 거부 누락] %s: egress 에 action=deny, protocol=all, 0.0.0.0/0 규칙이 없으면 모든 외부 송신이 열림", [rc.address])
}

has_egress_deny_all(rules) if {
	some rule in rules
	rule.traffic_type == "egress"
	rule.action == "deny"
	rule.protocol == "all"
	"0.0.0.0/0" in rule.cidr_list
}

egress_covers_443(rule) if rule.port == "443"

egress_covers_443(rule) if rule.protocol == "all"

egress_covers_443(rule) if rule.port in {null, ""}

private_cidr(cidr) if startswith(cidr, "10.")

private_cidr(cidr) if startswith(cidr, "192.168.")

# ---------- 규칙 3: 자원 예산 (vCPU 4 / 메모리 8GiB / 디스크 60GB) ----------
deny contains msg if {
	some rc in instances
	rc.change.after.service_offering != "Custom"
	not offerings[rc.change.after.service_offering]
	msg := sprintf("[허용되지 않은 VM 크기] %s: %s (허용: Custom, Small, Medium, Large, XLarge)", [rc.address, rc.change.after.service_offering])
}

# Custom 오퍼링은 details(cpuNumber, memory)로 크기를 정함. 값이 없으면 배포가 실패하므로 막음
deny contains msg if {
	some rc in instances
	rc.change.after.service_offering == "Custom"
	details := object.get(rc.change.after, "details", {})
	not details.cpuNumber
	msg := sprintf("[Custom 크기 누락] %s: details.cpuNumber / details.memory 를 지정해야 합니다", [rc.address])
}

vm_cpu(after) := to_number(after.details.cpuNumber) if after.service_offering == "Custom"

vm_cpu(after) := offerings[after.service_offering].cpu if after.service_offering != "Custom"

vm_mem(after) := to_number(after.details.memory) if after.service_offering == "Custom"

vm_mem(after) := offerings[after.service_offering].mem if after.service_offering != "Custom"

# 고정 오퍼링(Small 등)은 루트 디스크가 20GB 로 고정되어 root_disk_size 가 무시됨 (2026-12-02 실제 배포로 확인)
fixed_root_disk_gb := 20

vm_disk(after) := object.get(after, "root_disk_size", fixed_root_disk_gb) if after.service_offering == "Custom"

vm_disk(after) := max([object.get(after, "root_disk_size", 0), fixed_root_disk_gb]) if after.service_offering != "Custom"

total_cpu := sum([vm_cpu(rc.change.after) | some rc in instances])

total_mem := sum([vm_mem(rc.change.after) | some rc in instances])

total_disk := sum([vm_disk(rc.change.after) | some rc in instances])

deny contains msg if {
	total_cpu > budget.cpu
	msg := sprintf("[예산 초과] vCPU 합계 %d > %d", [total_cpu, budget.cpu])
}

deny contains msg if {
	total_mem > budget.mem
	msg := sprintf("[예산 초과] 메모리 합계 %dMiB > %dMiB", [total_mem, budget.mem])
}

deny contains msg if {
	total_disk > budget.disk_gb
	msg := sprintf("[예산 초과] 루트 디스크 합계 %dGB > %dGB", [total_disk, budget.disk_gb])
}

# ---------- 규칙 4: VM 은 SSH 키 로그인 + 삭제 시 디스크 반환 ----------
deny contains msg if {
	some rc in instances
	not rc.change.after.keypair
	msg := sprintf("[SSH 키 필수] %s: keypair 가 없으면 기본 비밀번호(ubuntu/ubuntu)로 접속될 수 있습니다", [rc.address])
}

deny contains msg if {
	some rc in instances
	rc.change.after.expunge != true
	msg := sprintf("[expunge 필수] %s: destroy 시 디스크가 남아 할당량을 계속 차지합니다", [rc.address])
}

# ---------- 규칙 5: 필수 태그 ----------
warn contains msg if {
	some rc in instances
	tags := object.get(rc.change.after, "tags", {})
	missing := required_tags - {k | some k, _ in tags}
	count(missing) > 0
	msg := sprintf("[태그 누락] %s: %v", [rc.address, missing])
}
