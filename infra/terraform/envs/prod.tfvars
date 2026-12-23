environment      = "prod"
data_environment = "PRODUCTION"
subnet_cidrs = {
  ru-central1-a = "10.20.1.0/24"
  ru-central1-d = "10.20.2.0/24"
  ru-central1-f = "10.20.3.0/24"
}
pod_cidr     = "10.120.0.0/16"
service_cidr = "10.121.0.0/16"

workers = {
  count_per_zone = 2
  cores          = 10
  memory_gib     = 20
}

postgresql_sizes = {
  commerce = { preset = "s3-c8-m32", disk_gib = 800, backup_retain_period_days = 30 }
  shared   = { preset = "s3-c8-m32", disk_gib = 192, backup_retain_period_days = 30 }
  tracking = { preset = "s3-c8-m32", disk_gib = 160, backup_retain_period_days = 7 }
}

cache_sizes = {
  menu     = { preset = "hm3-c2-m8", disk_gib = 16 }
  tracking = { preset = "hm3-c2-m8", disk_gib = 16 }
}

kafka = {
  preset              = "s3-c2-m8"
  disk_gib            = 32
  partitions          = 3
  min_insync_replicas = 2
  retention_ms        = 604800000
}

backup_server = {
  cores      = 80
  memory_gib = 320
  disk_gib   = 1116
}
