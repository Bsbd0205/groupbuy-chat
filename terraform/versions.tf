terraform {
  required_version = ">= 1.6.0"

  required_providers {
    cloudstack = {
      source  = "cloudstack/cloudstack"
      version = "~> 0.7.0"
    }
  }
}

# 인증 정보는 코드·tfvars 에 넣지 않고 환경변수로만 전달합니다.
#   CLOUDSTACK_API_KEY, CLOUDSTACK_SECRET_KEY
provider "cloudstack" {
  api_url = var.api_url
  timeout = 900
}
