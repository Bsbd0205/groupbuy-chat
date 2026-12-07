variable "api_url" {
  description = "CloudStack API 주소 (DKU Solid Cloud)"
  type        = string
  default     = "https://dku.kloud.zone/client/api"
}

variable "zone" {
  description = "배포할 Zone"
  type        = string
  default     = "DKU"
}

variable "name_prefix" {
  description = "모든 자원 이름 앞에 붙는 접두사 (기존 실습 VM 과 구분)"
  type        = string
  default     = "gbchat"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,14}$", var.name_prefix))
    error_message = "소문자로 시작하는 2~15자의 소문자·숫자·하이픈만 사용할 수 있습니다 (VM hostname 으로 쓰임)."
  }
}

# ---------------- 네트워크 ----------------
variable "vpc_cidr" {
  description = "VPC 전체 대역"
  type        = string
  default     = "10.10.0.0/16"
}

variable "web_cidr" {
  description = "web 서브넷 (앱 서버, 로드밸런서 대상)"
  type        = string
  default     = "10.10.1.0/24"
}

variable "data_cidr" {
  description = "data 서브넷 (MySQL, Redis, 모니터링) — 외부에서 직접 접근 불가"
  type        = string
  default     = "10.10.2.0/24"
}

variable "vpc_offering" {
  description = "VPC 오퍼링. 'Redundant VPC offering' 은 가상 라우터 2대(Active/Standby)로 LB·NAT 단일 장애점을 제거"
  type        = string
  default     = "Redundant VPC offering"
}

variable "web_network_offering" {
  description = "web 서브넷 오퍼링 (공인 로드밸런서 사용 가능)"
  type        = string
  default     = "DefaultIsolatedNetworkOfferingForVpcNetworks"
}

variable "data_network_offering" {
  description = "data 서브넷 오퍼링 (로드밸런서 없음)"
  type        = string
  default     = "DefaultIsolatedNetworkOfferingForVpcNetworksNoLB"
}

variable "admin_cidrs" {
  description = "SSH 접속을 허용할 관리자 대역 (VPN 접속 시 할당되는 대역). 0.0.0.0/0 은 정책으로 금지"
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) > 0 && !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs 에 0.0.0.0/0 을 넣을 수 없습니다."
  }
}

variable "service_cidrs" {
  description = "서비스(HTTP)에 접근할 수 있는 대역"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "ssh_mgmt_port_base" {
  description = "관리용 공인 IP 에서 앱 서버 SSH 로 포워딩할 시작 포트 (app-1 = base+1, app-2 = base+2)"
  type        = number
  default     = 2200
}

# ---------------- 컴퓨트 ----------------
variable "template" {
  description = "VM OS 이미지"
  type        = string
  default     = "Ubuntu_24.04"
}

variable "app_count" {
  description = "앱 서버 대수 (이중화를 위해 2 이상)"
  type        = number
  default     = 2

  validation {
    condition     = var.app_count >= 2 && var.app_count <= 3
    error_message = "앱 서버는 2~3대 (예산: 과제용 vCPU 4개)."
  }
}

# DKU 의 고정 오퍼링(Small·Medium·Large·XLarge)은 루트 디스크가 20GB 로 고정이라 root_disk_size 가 무시됨
# (4대 × 20GB = 80GB 로 예산 초과). 디스크를 지정할 수 있는 Custom 오퍼링에 CPU·메모리를 직접 지정해 사용
variable "app_offering" {
  description = "앱 서버 오퍼링 (Custom 이면 vm_cpu·vm_memory_mb 사용)"
  type        = string
  default     = "Custom"
}

variable "db_offering" {
  description = "DB 서버 오퍼링 (Custom 이면 vm_cpu·vm_memory_mb 사용)"
  type        = string
  default     = "Custom"
}

variable "vm_cpu" {
  description = "Custom 오퍼링 VM 의 vCPU 수 (DKU Custom 은 500MHz 고정)"
  type        = number
  default     = 1
}

variable "vm_memory_mb" {
  description = "Custom 오퍼링 VM 의 메모리(MiB, 최소 1024)"
  type        = number
  default     = 2048

  validation {
    condition     = var.vm_memory_mb >= 1024
    error_message = "DKU Custom 오퍼링의 최소 메모리는 1024MiB 입니다."
  }
}

variable "root_disk_size" {
  description = "VM 루트 디스크 크기(GB). Custom 오퍼링에서만 적용됨. 과제용 디스크 예산 60GB / 4대"
  type        = number
  default     = 15
}

variable "ssh_public_key_path" {
  description = "VM 에 등록할 SSH 공개키 경로 (개인키는 저장소 밖에 보관)"
  type        = string
  default     = "~/.ssh/gbchat_ed25519.pub"
}
