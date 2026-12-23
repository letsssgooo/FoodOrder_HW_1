terraform {
  required_version = ">= 1.14.9, < 2.0.0"

  backend "s3" {}

  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "0.265.0"
    }
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "2.1.0"
    }
  }
}

provider "yandex" {
  folder_id = var.folder_id
  zone      = local.zones[0]
}

locals {
  name         = "foodorder-${var.environment}"
  zones        = keys(var.subnet_cidrs)
  client_cidrs = concat(values(var.subnet_cidrs), [var.pod_cidr])
}
