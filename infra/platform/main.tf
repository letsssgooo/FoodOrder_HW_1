terraform {
  required_version = ">= 1.14.9, < 2.0.0"

  backend "s3" {}

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
  }
}

provider "helm" {
  kubernetes = {
    config_path    = pathexpand(var.kubeconfig_path)
    config_context = var.kube_context
  }
}

variable "kubeconfig_path" {
  type    = string
  default = "~/.kube/config"
}

variable "kube_context" {
  type = string
}

variable "monitoring_values_file" {
  type = string
}

variable "istio_replicas" {
  type = number
}

variable "gateway_public_ip" {
  description = "IPv4 из выхода ingress_public_ip облачной конфигурации того же окружения."
  type        = string
}

