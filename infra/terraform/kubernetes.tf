locals {
  kubernetes_version = "1.34"
}

resource "yandex_iam_service_account" "cluster" {
  name = "${local.name}-cluster"
}

resource "yandex_iam_service_account" "nodes" {
  name = "${local.name}-nodes"
}

resource "yandex_resourcemanager_folder_iam_member" "cluster" {
  for_each = toset(["k8s.clusters.agent", "vpc.publicAdmin"])

  folder_id = var.folder_id
  role      = each.value
  member    = "serviceAccount:${yandex_iam_service_account.cluster.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "images" {
  folder_id = var.folder_id
  role      = "container-registry.images.puller"
  member    = "serviceAccount:${yandex_iam_service_account.nodes.id}"
}

resource "yandex_kubernetes_cluster" "main" {
  name                    = local.name
  network_id              = yandex_vpc_network.main.id
  service_account_id      = yandex_iam_service_account.cluster.id
  node_service_account_id = yandex_iam_service_account.nodes.id
  cluster_ipv4_ranges     = [var.pod_cidr]
  service_ipv4_range      = var.service_cidr
  release_channel         = "REGULAR"

  master {
    version            = local.kubernetes_version
    public_ip          = length(var.kubernetes_api_cidrs) > 0
    security_group_ids = [yandex_vpc_security_group.kubernetes.id]

    dynamic "master_location" {
      for_each = yandex_vpc_subnet.zones

      content {
        zone      = master_location.key
        subnet_id = master_location.value.id
      }
    }
  }

  depends_on = [
    yandex_resourcemanager_folder_iam_member.cluster,
    yandex_resourcemanager_folder_iam_member.images,
  ]
}

resource "yandex_kubernetes_node_group" "workers" {
  for_each = yandex_vpc_subnet.zones

  name       = "${local.name}-workers-${each.key}"
  cluster_id = yandex_kubernetes_cluster.main.id
  version    = local.kubernetes_version

  instance_template {
    platform_id = "standard-v3"

    resources {
      cores         = var.workers.cores
      memory        = var.workers.memory_gib
      core_fraction = 100
    }

    boot_disk {
      size = 64
      type = "network-ssd"
    }

    network_interface {
      nat                = false
      subnet_ids         = [each.value.id]
      security_group_ids = [yandex_vpc_security_group.kubernetes.id]
    }
  }

  scale_policy {
    fixed_scale {
      size = var.workers.count_per_zone
    }
  }

  allocation_policy {
    location {
      zone = each.key
    }
  }
}

output "kubernetes_cluster_id" {
  value = yandex_kubernetes_cluster.main.id
}

output "ingress_public_ip" {
  value = one(yandex_vpc_address.ingress.external_ipv4_address).address
}
