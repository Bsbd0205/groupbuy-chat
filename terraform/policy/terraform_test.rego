# 정책이 실제로 위반을 걸러내는지 확인하는 테스트 (일부러 규칙을 어기는 입력 사용)
#   conftest verify -p policy
package main

import rego.v1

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
	vm("app1", "Small", 15), vm("app2", "Small", 15), vm("db1", "Small", 15), vm("db2", "Small", 15),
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
