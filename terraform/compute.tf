# ============================================================
#  VM 4대 (과제용 예산: vCPU 4 / 메모리 8GiB / 디스크 60GB)
#   app-1, app-2 : web 서브넷  — Spring Boot (Docker)
#   db-1         : data 서브넷 — MySQL primary, Redis primary
#   db-2         : data 서브넷 — MySQL replica, Redis replica, 모니터링
# ============================================================

locals {
  # 고정 사설 IP (설정 파일·모니터링 대상이 바뀌지 않도록)
  app_ips = [for i in range(var.app_count) : cidrhost(var.web_cidr, 11 + i)]
  db_ips = {
    "db-1" = cidrhost(var.data_cidr, 11)
    "db-2" = cidrhost(var.data_cidr, 12)
  }

  # Custom 오퍼링이면 크기를 details 로 전달 (고정 오퍼링이면 null)
  custom_details = {
    cpuNumber = tostring(var.vm_cpu)
    memory    = tostring(var.vm_memory_mb)
  }

  common_tags = {
    project = "groupbuy-chat"
    purpose = "infra-final-assignment"
  }
}

resource "cloudstack_ssh_keypair" "admin" {
  name       = "${var.name_prefix}-admin"
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "cloudstack_instance" "app" {
  count = var.app_count

  name             = "${var.name_prefix}-app-${count.index + 1}"
  display_name     = "${var.name_prefix}-app-${count.index + 1}"
  zone             = var.zone
  template         = var.template
  service_offering = var.app_offering
  details          = var.app_offering == "Custom" ? local.custom_details : null
  root_disk_size   = var.root_disk_size
  network_id       = cloudstack_network.web.id
  ip_address       = local.app_ips[count.index]
  keypair          = cloudstack_ssh_keypair.admin.name
  expunge          = true # destroy 시 디스크까지 삭제 (할당량 반환)

  # gzip 으로 줄여 메타데이터 응답이 패킷 하나(MTU 1450)에 들어가게 함. cloud-init 이 자동으로 풀어서 사용
  user_data = base64gzip(templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    hostname = "${var.name_prefix}-app-${count.index + 1}"
    role     = "app"
  }))

  tags = merge(local.common_tags, { role = "app" })
}

resource "cloudstack_instance" "db" {
  for_each = local.db_ips

  name             = "${var.name_prefix}-${each.key}"
  display_name     = "${var.name_prefix}-${each.key}"
  zone             = var.zone
  template         = var.template
  service_offering = var.db_offering
  details          = var.db_offering == "Custom" ? local.custom_details : null
  root_disk_size   = var.root_disk_size
  network_id       = cloudstack_network.data.id
  ip_address       = each.value
  keypair          = cloudstack_ssh_keypair.admin.name
  expunge          = true

  # gzip 으로 줄여 메타데이터 응답이 패킷 하나(MTU 1450)에 들어가게 함. cloud-init 이 자동으로 풀어서 사용
  user_data = base64gzip(templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    hostname = "${var.name_prefix}-${each.key}"
    role     = "db"
  }))

  tags = merge(local.common_tags, { role = "db" })
}
