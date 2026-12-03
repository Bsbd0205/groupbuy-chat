output "service_url" {
  description = "서비스 접속 주소 (로드밸런서)"
  value       = "http://${cloudstack_ipaddress.service.ip_address}"
}

output "mgmt_ip" {
  description = "관리용 공인 IP (SSH 포트포워딩)"
  value       = cloudstack_ipaddress.mgmt.ip_address
}

output "app_private_ips" {
  description = "앱 서버 사설 IP"
  value       = { for i, vm in cloudstack_instance.app : vm.name => vm.ip_address }
}

output "db_private_ips" {
  description = "DB 서버 사설 IP"
  value       = { for k, vm in cloudstack_instance.db : vm.name => vm.ip_address }
}

output "ssh_config" {
  description = "~/.ssh/config 에 붙여 넣을 접속 설정 (DB 는 app-1 경유)"
  # 템플릿 지시자(%{for}) 대신 join 으로 만들어 들여쓰기가 깨지지 않게 함
  value = join("", concat(
    [for i, vm in cloudstack_instance.app : <<-EOT
      Host ${vm.name}
        HostName ${cloudstack_ipaddress.mgmt.ip_address}
        Port ${var.ssh_mgmt_port_base + i + 1}
        User ubuntu
        IdentityFile ${trimsuffix(var.ssh_public_key_path, ".pub")}
        IdentitiesOnly yes
      EOT
    ],
    [for k, vm in cloudstack_instance.db : <<-EOT
      Host ${vm.name}
        HostName ${vm.ip_address}
        User ubuntu
        ProxyJump ${cloudstack_instance.app[0].name}
        IdentityFile ${trimsuffix(var.ssh_public_key_path, ".pub")}
        IdentitiesOnly yes
      EOT
    ],
  ))
}
