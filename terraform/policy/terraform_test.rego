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

good_plan := {"variables": {"data_cidr": {"value": "10.10.2.0/24"}}, "resource_changes": [
	custom_vm("app1", 15), custom_vm("app2", 15), custom_vm("db1", 15), custom_vm("db2", 15),
	acl("web", [
		{"rule_number": 10, "traffic_type": "ingress", "port": "8080", "cidr_list": ["0.0.0.0/0"]},
		{"rule_number": 20, "traffic_type": "ingress", "port": "22", "cidr_list": ["10.8.0.0/24"]},
		{"rule_number": 33, "traffic_type": "ingress", "port": "8081", "cidr_list": ["10.10.2.0/24"]},
		{"rule_number": 100, "traffic_type": "egress", "protocol": "all", "port": null, "cidr_list": ["10.10.0.0/16"]},
		{"rule_number": 110, "traffic_type": "egress", "protocol": "tcp", "port": "80", "cidr_list": ["0.0.0.0/0"]},
		{"rule_number": 120, "traffic_type": "egress", "protocol": "udp", "port": "53", "cidr_list": ["0.0.0.0/0"]},
		{"rule_number": 900, "traffic_type": "egress", "action": "deny", "protocol": "all", "port": null, "cidr_list": ["0.0.0.0/0"]},
	]),
	acl("data", [
		{"rule_number": 10, "traffic_type": "ingress", "port": "3306", "cidr_list": ["10.10.1.0/24"]},
		{"rule_number": 111, "traffic_type": "egress", "protocol": "tcp", "port": "443", "cidr_list": ["0.0.0.0/0"]},
		{"rule_number": 900, "traffic_type": "egress", "action": "deny", "protocol": "all", "port": null, "cidr_list": ["0.0.0.0/0"]},
	]),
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

# 시나리오 S4: 앱 서버(web)의 외부 https 송신 금지. data 서브넷의 443 은 허용(good_plan 에 포함)
test_web_https_egress_denied if {
	bad := {"resource_changes": [acl("web", [{"rule_number": 111, "traffic_type": "egress", "protocol": "tcp", "port": "443", "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[앱 서버 외부 https 금지]")
}

test_web_all_protocol_egress_to_world_denied if {
	bad := {"resource_changes": [acl("web", [{"rule_number": 105, "traffic_type": "egress", "protocol": "all", "port": null, "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[앱 서버 외부 https 금지]")
}

test_web_without_egress_deny_all_denied if {
	bad := {"resource_changes": [acl("web", [{"rule_number": 110, "traffic_type": "egress", "protocol": "tcp", "port": "80", "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[송신 기본 거부 누락]")
}

test_data_without_egress_deny_all_denied if {
	bad := {"resource_changes": [acl("data", [{"rule_number": 111, "traffic_type": "egress", "protocol": "tcp", "port": "443", "cidr_list": ["0.0.0.0/0"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[송신 기본 거부 누락]")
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

test_mgmt_port_open_to_vpn_denied if {
	bad := {"variables": {"data_cidr": {"value": "10.10.2.0/24"}}, "resource_changes": [acl("web", [{"rule_number": 33, "traffic_type": "ingress", "port": "8081", "cidr_list": ["10.0.0.0/8"]}])]}
	some msg in deny with input as bad
	startswith(msg, "[관리 포트 노출 금지]")
}

test_lb_to_mgmt_port_denied if {
	bad := {"resource_changes": [{"address": "cloudstack_loadbalancer_rule.app", "type": "cloudstack_loadbalancer_rule", "change": {"actions": ["create"], "after": {"private_port": 8081}}}]}
	some msg in deny with input as bad
	startswith(msg, "[관리 포트 노출 금지]")
}
