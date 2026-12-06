# ============================================================
#  VPC + 서브넷 2개 (web / data) + 서브넷별 ACL
#
#   인터넷/VPN ─▶ [VPC 가상 라우터 (Redundant)] ─┬─ web  10.10.1.0/24 : app-1, app-2
#                                                  └─ data 10.10.2.0/24 : db-1, db-2
# ============================================================

resource "cloudstack_vpc" "main" {
  name           = "${var.name_prefix}-vpc"
  display_text   = "GroupBuy Chat VPC (인프라 기말과제)"
  cidr           = var.vpc_cidr
  vpc_offering   = var.vpc_offering
  network_domain = "${var.name_prefix}.internal"
  zone           = var.zone
}

# ---------------- 서브넷별 ACL 규칙 (표 형태로 관리) ----------------
locals {
  # 두 서브넷 공통: 나가는 트래픽은 VPC 내부 + 패키지 설치(http) + DNS/NTP 만 허용
  common_egress = [
    { n = 100, proto = "all", port = null, cidrs = [var.vpc_cidr], desc = "to other tiers in VPC" },
    { n = 110, proto = "tcp", port = "80", cidrs = ["0.0.0.0/0"], desc = "package download (http)" },
    { n = 120, proto = "udp", port = "53", cidrs = ["0.0.0.0/0"], desc = "dns" },
    { n = 121, proto = "udp", port = "123", cidrs = ["0.0.0.0/0"], desc = "ntp" },
  ]
  # 외부 https 는 data 서브넷만: Alertmanager → Discord·healthchecks.io, 모니터링 이미지 받기.
  # web 서브넷(앱 서버)은 외부 https 가 필요 없다(앱 이미지는 ssh 로 전달, 패키지는 Ubuntu 저장소 http).
  # 인터넷에 노출된 앱 서버가 침해돼도 https 로 데이터를 빼낼 수 없게 막음 (시나리오 S4, scenarios/S4-egress-secret-leak.md)
  data_https_egress = [
    { n = 111, proto = "tcp", port = "443", cidrs = ["0.0.0.0/0"], desc = "package/image download (https)" },
  ]

  web_ingress = [
    { n = 10, proto = "tcp", port = "8080", cidrs = var.service_cidrs, desc = "app via load balancer" },
    { n = 20, proto = "tcp", port = "22", cidrs = var.admin_cidrs, desc = "ssh from admin (VPN) only" },
    # 30 은 8081 전환(앱 배포·Prometheus 수집 대상 변경)을 마친 뒤 삭제. desc 를 바꾸면 규칙이 재생성돼 수집이 잠깐 끊기므로 그대로 둠
    { n = 30, proto = "tcp", port = "8080", cidrs = [var.data_cidr], desc = "prometheus scrape: app metrics" },
    # 앱 지표·관리 기능(actuator)은 서비스 포트(8080)와 분리한 관리 포트 8081 에서만 연다. LB 는 8080 만 전달하므로
    # VPN 사용자는 /actuator/prometheus 를 볼 수 없고, Prometheus(data 서브넷)만 수집한다
    { n = 33, proto = "tcp", port = "8081", cidrs = [var.data_cidr], desc = "prometheus scrape: app management port" },
    { n = 31, proto = "tcp", port = "9100", cidrs = [var.data_cidr], desc = "prometheus scrape: node_exporter" },
    { n = 32, proto = "tcp", port = "26379", cidrs = [var.data_cidr], desc = "redis sentinel on app-1 (3rd voter)" },
    { n = 40, proto = "icmp", port = null, cidrs = [var.vpc_cidr], desc = "ping from inside VPC" },
  ]

  data_ingress = [
    { n = 10, proto = "tcp", port = "3306", cidrs = [var.web_cidr], desc = "mysql from web tier" },
    { n = 11, proto = "tcp", port = "6379", cidrs = [var.web_cidr], desc = "redis from web tier" },
    { n = 12, proto = "tcp", port = "26379", cidrs = [var.web_cidr], desc = "redis sentinel from web tier" },
    # 업로드 이미지 공유 디렉터리(db-2 NFSv4). 앱 서버마다 따로 저장하면 LB 가 다른 서버로 보낸 요청이 404 (config/deploy.sh nfs_server)
    { n = 13, proto = "tcp", port = "2049", cidrs = [var.web_cidr], desc = "nfs (shared uploads) from web tier" },
    { n = 20, proto = "tcp", port = "22", cidrs = [var.web_cidr], desc = "ssh via bastion (app-1)" },
    { n = 30, proto = "tcp", port = "3000", cidrs = [var.web_cidr], desc = "grafana via ssh tunnel" },
    { n = 40, proto = "icmp", port = null, cidrs = [var.vpc_cidr], desc = "ping from inside VPC" },
  ]

  # DKU CloudStack 의 ACL 은 허용 규칙에 없는 송신을 기본으로 막지 않는다(2026-12-05 S4 훈련에서 확인:
  # 443 허용 규칙을 지운 뒤에도 외부 443·853 연결이 됨). 그래서 두 서브넷 모두 허용 목록 끝에 '나머지 거부'를 명시한다.
  # 규칙은 번호 순으로 평가되므로 100~121 의 허용이 먼저 적용된다. 응답 트래픽(들어온 연결)은 상태 추적으로 통과
  egress_deny_all = [
    { n = 900, proto = "all", port = null, cidrs = ["0.0.0.0/0"], desc = "deny all other egress (no implicit deny)", action = "deny" },
  ]

  acl_rules = {
    web = concat(
      [for r in local.web_ingress : merge(r, { dir = "ingress" })],
      [for r in concat(local.common_egress, local.egress_deny_all) : merge(r, { dir = "egress" })],
    )
    data = concat(
      [for r in local.data_ingress : merge(r, { dir = "ingress" })],
      [for r in concat(local.common_egress, local.data_https_egress, local.egress_deny_all) : merge(r, { dir = "egress" })],
    )
  }
}

resource "cloudstack_network_acl" "tier" {
  for_each = local.acl_rules

  name        = "${var.name_prefix}-${each.key}-acl"
  description = "${each.key} tier ACL"
  vpc_id      = cloudstack_vpc.main.id
}

resource "cloudstack_network_acl_ruleset" "tier" {
  for_each = local.acl_rules

  acl_id = cloudstack_network_acl.tier[each.key].id

  dynamic "rule" {
    for_each = each.value
    content {
      rule_number  = rule.value.n
      description  = rule.value.desc
      action       = try(rule.value.action, "allow")
      traffic_type = rule.value.dir
      protocol     = rule.value.proto
      port         = rule.value.port
      cidr_list    = rule.value.cidrs
      icmp_type    = rule.value.proto == "icmp" ? -1 : null
      icmp_code    = rule.value.proto == "icmp" ? -1 : null
    }
  }
}

# ---------------- 서브넷 ----------------
resource "cloudstack_network" "web" {
  name             = "${var.name_prefix}-web"
  display_text     = "web tier"
  cidr             = var.web_cidr
  network_offering = var.web_network_offering
  vpc_id           = cloudstack_vpc.main.id
  acl_id           = cloudstack_network_acl.tier["web"].id
  zone             = var.zone
}

resource "cloudstack_network" "data" {
  name             = "${var.name_prefix}-data"
  display_text     = "data tier"
  cidr             = var.data_cidr
  network_offering = var.data_network_offering
  vpc_id           = cloudstack_vpc.main.id
  acl_id           = cloudstack_network_acl.tier["data"].id
  zone             = var.zone
}
