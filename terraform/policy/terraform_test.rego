# 정책이 실제로 위반을 걸러내는지 확인하는 테스트 (일부러 규칙을 어기는 입력 사용)
#   conftest verify -p policy
package main

import rego.v1

custom_vm(name, disk) := json.patch(vm(name, "Custom", disk), [{"op": "add", "path": "/change/after/details", "value": {"cpuNumber": "1", "memory": "2048"}}])

vm(name, offering, disk) := {
	"address": sprintf("cloudstack_instance.%s", [name]),
	"type": "cloudstack_instance",
	"change": {"actions": ["create"], "after": {
		"service_offering": offering,
		"root_disk_size": disk,
		"keypair": "gbchat-admin",
		"expunge": true,
		"tags": {"project": "groupbuy-chat", "purpose": "x", "role": "app"},
	}},
}

acl(key, rules) := {
	"address": sprintf("cloudstack_network_acl_ruleset.tier[\"%s\"]", [key]),
	"type": "cloudstack_network_acl_ruleset",
	"change": {"actions": ["create"], "after": {"rule": rules}},
}

good_plan := {"resource_changes": [
	custom_vm("app1", 15), custom_vm("app2", 15), custom_vm("db1", 15), custom_vm("db2", 15),
	acl("web", [
		{"rule_number": 10, "traffic_type": "ingress", "port": "8080", "cidr_list": ["0.0.0.0/0"]},
		{"rule_number": 20, "traffic_type": "ingress", "port": "22", "cidr_list": ["10.8.0.0/24"]},
	]),
	acl("data", [{"rule_number": 10, "traffic_type": "ingress", "port": "3306", "cidr_list": ["10.10.1.0/24"]}]),
]}

test_good_plan_passes if {
	count(deny) == 0 with input as good_plan
	count(warn) == 0 with input as good_plan
}

test_ssh_open_to_world_denied if {
	bad := {"resource_changes": [acl("web", [{"rule_number": 20, "traffic_type": "ingress", "port": "22", "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[SSH 전체 공개 금지]")
}

test_db_open_to_world_denied if {
	bad := {"resource_changes": [acl("data", [{"rule_number": 10, "traffic_type": "ingress", "port": "3306", "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[DB 외부 노출 금지]")
}

test_cpu_budget_exceeded_denied if {
	bad := {"resource_changes": [vm("app1", "Small", 15), vm("db1", "Large", 15)]}
	some msg in deny with input as bad
	startswith(msg, "[예산 초과] vCPU")
}

test_disk_budget_exceeded_denied if {
	bad := {"resource_changes": [vm("a", "Small", 40), vm("b", "Small", 40)]}
	some msg in deny with input as bad
	startswith(msg, "[예산 초과] 루트 디스크")
}

test_missing_keypair_denied if {
	v := vm("app1", "Small", 15)
	bad := {"resource_changes": [json.remove(v, ["change/after/keypair"])]}
	some msg in deny with input as bad
	startswith(msg, "[SSH 키 필수]")
}

test_deleted_resources_ignored if {
	v := vm("old", "XLarge", 100)
	gone := json.patch(v, [{"op": "replace", "path": "/change/actions", "value": ["delete"]}])
	count(deny) == 0 with input as {"resource_changes": [gone]}
}

# 2026-12-02 실제 사고: Small 은 루트 디스크가 20GB 고정이라 15GB 로 적어도 4대 = 80GB
test_fixed_offering_disk_counted_as_20gb if {
	bad := {"resource_changes": [vm("a", "Small", 15), vm("b", "Small", 15), vm("c", "Small", 15), vm("d", "Small", 15)]}
	some msg in deny with input as bad
	msg == "[예산 초과] 루트 디스크 합계 80GB > 60GB"
}

test_custom_size_counted_from_details if {
	big := json.patch(custom_vm("a", 15), [{"op": "replace", "path": "/change/after/details/cpuNumber", "value": "5"}])
	some msg in deny with input as {"resource_changes": [big]}
	startswith(msg, "[예산 초과] vCPU")
}

test_custom_without_details_denied if {
	some msg in deny with input as {"resource_changes": [vm("a", "Custom", 15)]}
	startswith(msg, "[Custom 크기 누락]")
}
