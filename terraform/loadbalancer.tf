# ============================================================
#  공인 IP 2개
#   1) 서비스용 : 로드밸런서 :80 → app-1, app-2 :8080
#   2) 관리용   : SSH 포트포워딩 (app 서버만 노출, DB 는 app-1 을 경유지로 접속)
# ============================================================

resource "cloudstack_ipaddress" "service" {
  vpc_id = cloudstack_vpc.main.id
  zone   = var.zone
  tags   = merge(local.common_tags, { role = "service-lb" })
}

resource "cloudstack_ipaddress" "mgmt" {
  vpc_id = cloudstack_vpc.main.id
  zone   = var.zone
  tags   = merge(local.common_tags, { role = "mgmt-ssh" })
}

resource "cloudstack_loadbalancer_rule" "http" {
  name          = "${var.name_prefix}-http"
  description   = "HTTP + WebSocket to app tier"
  ip_address_id = cloudstack_ipaddress.service.id
  network_id    = cloudstack_network.web.id
  # WebSocket 은 연결이 오래 유지되므로 연결 수가 적은 서버로 보내는 leastconn 사용
  algorithm    = "leastconn"
  protocol     = "tcp"
  public_port  = 80
  private_port = 8080
  member_ids   = cloudstack_instance.app[*].id
}

resource "cloudstack_port_forward" "ssh" {
  ip_address_id = cloudstack_ipaddress.mgmt.id

  dynamic "forward" {
    for_each = cloudstack_instance.app
    content {
      protocol           = "tcp"
      public_port        = var.ssh_mgmt_port_base + forward.key + 1
      private_port       = 22
      virtual_machine_id = forward.value.id
    }
  }
}
