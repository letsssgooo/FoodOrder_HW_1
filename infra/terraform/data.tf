locals {
  postgresql_databases = {
    auth     = "shared"
    profiles = "shared"
    catalog  = "shared"
    cart     = "shared"
    orders   = "commerce"
    payments = "commerce"
    delivery = "commerce"
    tracking = "tracking"
  }

  kafka_topics = toset(["order-events", "payment-commands", "payment-events", "delivery-events"])
  kafka_permissions = {
    orders = {
      produces = ["order-events", "payment-commands"]
      consumes = ["payment-events", "delivery-events"]
    }
    payments = {
      produces = ["payment-events"]
      consumes = ["payment-commands", "delivery-events"]
    }
    delivery = {
      produces = ["delivery-events"]
      consumes = ["order-events"]
    }
    tracking = {
      produces = []
      consumes = ["delivery-events"]
    }
  }
}

resource "yandex_mdb_postgresql_cluster" "databases" {
  for_each = var.postgresql_sizes

  name               = "${local.name}-pg-${each.key}"
  environment        = var.data_environment
  network_id         = yandex_vpc_network.main.id
  security_group_ids = [yandex_vpc_security_group.data.id]

  config {
    version                   = "17"
    backup_retain_period_days = each.value.backup_retain_period_days
    postgresql_config = merge(
      { synchronous_commit = "on" },
      local.backup_enabled ? { wal_level = "LOGICAL", sync_replication_slots = "true" } : {}
    )

    resources {
      resource_preset_id = each.value.preset
      disk_type_id       = "network-ssd"
      disk_size          = each.value.disk_gib
    }
  }

  dynamic "host" {
    for_each = yandex_vpc_subnet.zones

    content {
      zone             = host.key
      subnet_id        = host.value.id
      assign_public_ip = false
    }
  }
}

resource "yandex_mdb_postgresql_user" "service" {
  for_each = local.postgresql_databases

  cluster_id = yandex_mdb_postgresql_cluster.databases[each.value].id
  name       = each.key
  password   = var.postgresql_passwords[each.key]
}

resource "yandex_mdb_postgresql_database" "service" {
  for_each = local.postgresql_databases

  cluster_id = yandex_mdb_postgresql_cluster.databases[each.value].id
  name       = each.key
  owner      = yandex_mdb_postgresql_user.service[each.key].name
}

resource "yandex_mdb_redis_cluster_v2" "caches" {
  for_each = var.cache_sizes

  name               = "${local.name}-cache-${each.key}"
  environment        = var.data_environment
  network_id         = yandex_vpc_network.main.id
  security_group_ids = [yandex_vpc_security_group.data.id]
  sharded            = false
  tls_enabled        = true

  config = {
    version  = "8.0-valkey"
    password = var.cache_passwords[each.key]
  }

  resources = {
    resource_preset_id = each.value.preset
    disk_type_id       = "network-ssd"
    disk_size          = each.value.disk_gib
  }

  hosts = {
    for zone, subnet in yandex_vpc_subnet.zones : zone => {
      zone             = zone
      subnet_id        = subnet.id
      assign_public_ip = false
    }
  }
}

resource "yandex_mdb_kafka_cluster" "events" {
  name               = "${local.name}-events"
  environment        = var.data_environment
  network_id         = yandex_vpc_network.main.id
  subnet_ids         = [for subnet in yandex_vpc_subnet.zones : subnet.id]
  security_group_ids = [yandex_vpc_security_group.data.id]

  config {
    version          = "3.9"
    zones            = local.zones
    brokers_count    = 1
    assign_public_ip = false

    kafka {
      resources {
        resource_preset_id = var.kafka.preset
        disk_type_id       = "network-ssd"
        disk_size          = var.kafka.disk_gib
      }
    }
  }
}

resource "yandex_mdb_kafka_topic" "events" {
  for_each = local.kafka_topics

  cluster_id         = yandex_mdb_kafka_cluster.events.id
  name               = each.key
  partitions         = var.kafka.partitions
  replication_factor = length(local.zones)

  topic_config {
    cleanup_policy      = "CLEANUP_POLICY_DELETE"
    min_insync_replicas = var.kafka.min_insync_replicas
    retention_ms        = var.kafka.retention_ms
    segment_bytes       = 268435456
  }
}

resource "yandex_mdb_kafka_user" "service" {
  for_each = local.kafka_permissions

  cluster_id = yandex_mdb_kafka_cluster.events.id
  name       = each.key
  password   = var.kafka_passwords[each.key]

  dynamic "permission" {
    for_each = each.value.produces

    content {
      topic_name = yandex_mdb_kafka_topic.events[permission.value].name
      role       = "ACCESS_ROLE_PRODUCER"
    }
  }

  dynamic "permission" {
    for_each = each.value.consumes

    content {
      topic_name = yandex_mdb_kafka_topic.events[permission.value].name
      role       = "ACCESS_ROLE_CONSUMER"
    }
  }
}

resource "yandex_storage_bucket" "photos" {
  folder_id             = var.folder_id
  bucket_prefix         = "${local.name}-photos-"
  default_storage_class = "STANDARD"

  anonymous_access_flags {
    read        = true
    list        = false
    config_read = false
  }

}

output "photos_bucket" {
  value = yandex_storage_bucket.photos.bucket
}

output "postgresql_endpoints" {
  description = "Хосты PostgreSQL для переподключения к актуальному мастеру."
  value = {
    for cluster, resource in yandex_mdb_postgresql_cluster.databases :
    cluster => sort([for host in resource.host : "${host.fqdn}:6432"])
  }
}

output "cache_endpoints" {
  value = {
    for cache, resource in yandex_mdb_redis_cluster_v2.caches :
    cache => "c-${resource.id}.rw.mdb.yandexcloud.net:6380"
  }
}

output "kafka_bootstrap" {
  value = "c-${yandex_mdb_kafka_cluster.events.id}.mdb.yandexcloud.net:9091"
}
