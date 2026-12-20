resource "yandex_vpc_network" "main" {
  name = local.name
}

resource "yandex_vpc_gateway" "nat" {
  name = "${local.name}-nat"

  shared_egress_gateway {}
}

resource "yandex_vpc_route_table" "private" {
  name       = "${local.name}-private"
  network_id = yandex_vpc_network.main.id

  static_route {
    destination_prefix = "0.0.0.0/0"
    gateway_id         = yandex_vpc_gateway.nat.id
  }
}

resource "yandex_vpc_subnet" "zones" {
  for_each = var.subnet_cidrs

  name           = "${local.name}-${each.key}"
  zone           = each.key
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = [each.value]
  route_table_id = yandex_vpc_route_table.private.id
}

resource "yandex_vpc_address" "ingress" {
  name = "${local.name}-ingress"

  external_ipv4_address {
    zone_id = local.zones[0]
  }
}

resource "yandex_vpc_security_group" "kubernetes" {
  name       = "${local.name}-k8s"
  network_id = yandex_vpc_network.main.id

  ingress {
    protocol          = "TCP"
    predefined_target = "loadbalancer_healthchecks"
    from_port         = 0
    to_port           = 65535
  }

  ingress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
    from_port         = 0
    to_port           = 65535
  }

  ingress {
    protocol       = "ANY"
    v4_cidr_blocks = [var.pod_cidr, var.service_cidr]
    from_port      = 0
    to_port        = 65535
  }

  ingress {
    protocol       = "TCP"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 30080
  }

  dynamic "ingress" {
    for_each = length(var.kubernetes_api_cidrs) == 0 ? [] : [var.kubernetes_api_cidrs]

    content {
      protocol       = "TCP"
      v4_cidr_blocks = ingress.value
      port           = 443
    }
  }

  ingress {
    protocol       = "TCP"
    v4_cidr_blocks = values(var.subnet_cidrs)
    port           = 443
  }

  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 0
    to_port        = 65535
  }
}

resource "yandex_vpc_security_group" "data" {
  name       = "${local.name}-data"
  network_id = yandex_vpc_network.main.id

  dynamic "ingress" {
    for_each = toset([6432, 6380, 9091])

    content {
      protocol       = "TCP"
      v4_cidr_blocks = local.client_cidrs
      port           = ingress.value
    }
  }
}
