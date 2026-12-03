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
  # 두 서브넷 공통: 나가는 트래픽은 VPC 내부 + 패키지 설치(http/https) + DNS/NTP 만 허용
  common_egress = [
    { n = 100, proto = "all", port = null, cidrs = [var.vpc_cidr], desc = "to other tiers in VPC" },
    { n = 110, proto = "tcp", port = "80", cidrs = ["0.0.0.0/0"], desc = "package download (http)" },
    { n = 111, proto = "tcp", port = "443", cidrs = ["0.0.0.0/0"], desc = "package/image download (https)" },
    { n = 120, proto = "udp", port = "53", cidrs = ["0.0.0.0/0"], desc = "dns" },
    { n = 121, proto = "udp", port = "123", cidrs = ["0.0.0.0/0"], desc = "ntp" },
  ]

  web_ingress = [
    { n = 10, proto = "tcp", port = "8080", cidrs = var.service_cidrs, desc = "app via load balancer" },
    { n = 20, proto = "tcp", port = "22", cidrs = var.admin_cidrs, desc = "ssh from admin (VPN) only" },
    { n = 30, proto = "tcp", port = "8080", cidrs = [var.data_cidr], desc = "prometheus scrape: app metrics" },
    { n = 31, proto = "tcp", port = "9100", cidrs = [var.data_cidr], desc = "prometheus scrape: node_exporter" },
    { n = 32, proto = "tcp", port = "26379", cidrs = [var.data_cidr], desc = "redis sentinel on app-1 (3rd voter)" },
    { n = 40, proto = "icmp", port = null, cidrs = [var.vpc_cidr], desc = "ping from inside VPC" },
  ]

  data_ingress = [
    { n = 10, proto = "tcp", port = "3306", cidrs = [var.web_cidr], desc = "mysql from web tier" },
    { n = 11, proto = "tcp", port = "6379", cidrs = [var.web_cidr], desc = "redis from web tier" },
    { n = 12, proto = "tcp", port = "26379", cidrs = [var.web_cidr], desc = "redis sentinel from web tier" },
    { n = 20, proto = "tcp", port = "22", cidrs = [var.web_cidr], desc = "ssh via bastion (app-1)" },
    { n = 30, proto = "tcp", port = "3000", cidrs = [var.web_cidr], desc = "grafana via ssh tunnel" },
    { n = 40, proto = "icmp", port = null, cidrs = [var.vpc_cidr], desc = "ping from inside VPC" },
  ]

  acl_rules = {
    web = concat(
      [for r in local.web_ingress : merge(r, { dir = "ingress" })],
      [for r in local.common_egress : merge(r, { dir = "egress" })],
    )
    data = concat(
      [for r in local.data_ingress : merge(r, { dir = "ingress" })],
      [for r in local.common_egress : merge(r, { dir = "egress" })],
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
      action       = "allow"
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
