environment      = "dev"
data_environment = "PRESTABLE"
subnet_cidrs     = { ru-central1-a = "10.10.1.0/24" }
pod_cidr         = "10.110.0.0/16"
service_cidr     = "10.111.0.0/16"

workers = {
  count_per_zone = 1
  cores          = 4
  memory_gib     = 8
}

postgresql_sizes = {
  commerce = { preset = "s3-c2-m8", disk_gib = 10, backup_retain_period_days = 7 }
  shared   = { preset = "s3-c2-m8", disk_gib = 10, backup_retain_period_days = 7 }
  tracking = { preset = "s3-c2-m8", disk_gib = 10, backup_retain_period_days = 7 }
}

cache_sizes = {
  menu     = { preset = "b3-c1-m4", disk_gib = 8 }
  tracking = { preset = "b3-c1-m4", disk_gib = 8 }
}

kafka = {
  preset              = "s3-c2-m8"
  disk_gib            = 10
  partitions          = 1
  min_insync_replicas = 1
  retention_ms        = 86400000
}
