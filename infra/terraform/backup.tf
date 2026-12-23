provider "openstack" {
  auth_url = "https://cloud.api.selcloud.ru/identity/v3"
  region   = "ru-3"
}

locals {
  backup_enabled = var.backup_server != null
  photo_shards = {
    photos-0 = "[0-3]"
    photos-1 = "[4-7]"
    photos-2 = "[89ab]"
    photos-3 = "[c-f]"
  }
}

resource "openstack_objectstorage_container_v1" "backups" {
  for_each = local.backup_enabled ? toset(concat(["postgresql"], keys(local.photo_shards))) : toset([])
  name     = "${local.name}-backup-${each.key}-${var.folder_id}"
  metadata = { type = "private" }
}

resource "yandex_iam_service_account" "backup_photos" {
  count = local.backup_enabled ? 1 : 0
  name  = "${local.name}-backup-photos"
}

resource "yandex_resourcemanager_folder_iam_member" "backup_photos" {
  count     = local.backup_enabled ? 1 : 0
  folder_id = var.folder_id
  role      = "storage.viewer"
  member    = "serviceAccount:${yandex_iam_service_account.backup_photos[0].id}"
}

resource "yandex_mdb_postgresql_user" "backup" {
  for_each = local.backup_enabled ? var.postgresql_sizes : {}

  cluster_id = yandex_mdb_postgresql_cluster.databases[each.key].id
  name       = "backup"
  password   = var.backup_postgresql_passwords[each.key]
  grants     = ["mdb_replication", "mdb_read_all_data"]

  dynamic "permission" {
    for_each = {
      for database, cluster in local.postgresql_databases : database => cluster
      if cluster == each.key
    }
    content {
      database_name = yandex_mdb_postgresql_database.service[permission.key].name
    }
  }
}

data "yandex_compute_image" "backup" {
  count     = local.backup_enabled ? 1 : 0
  family    = "debian-13"
  folder_id = "standard-images"
}

resource "yandex_vpc_security_group" "backup" {
  count      = local.backup_enabled ? 1 : 0
  name       = "${local.name}-backup"
  network_id = yandex_vpc_network.main.id

  ingress {
    protocol       = "TCP"
    port           = 22
    v4_cidr_blocks = var.backup_admin_cidrs
  }

  ingress {
    protocol       = "TCP"
    port           = 5432
    v4_cidr_blocks = local.client_cidrs
  }

  egress {
    protocol       = "ANY"
    from_port      = 0
    to_port        = 65535
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_compute_disk" "backup" {
  count = local.backup_enabled ? 1 : 0
  name  = "${local.name}-backup"
  zone  = local.zones[0]
  type  = "network-ssd-io-m3"
  size  = var.backup_server.disk_gib
}

resource "yandex_compute_instance" "backup" {
  count       = local.backup_enabled ? 1 : 0
  name        = "${local.name}-backup"
  zone        = local.zones[0]
  platform_id = "standard-v3"

  resources {
    cores         = var.backup_server.cores
    memory        = var.backup_server.memory_gib
    core_fraction = 100
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.backup[0].id
      type     = "network-ssd"
      size     = 64
    }
  }

  secondary_disk {
    disk_id     = yandex_compute_disk.backup[0].id
    device_name = "backup-data"
    auto_delete = false
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.zones[local.zones[0]].id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.backup[0].id]
  }

  metadata = {
    user-data = "#cloud-config\n${yamlencode({
      users = [{
        name                = "backup-admin"
        sudo                = "ALL=(ALL) NOPASSWD:ALL"
        ssh_authorized_keys = [var.backup_ssh_key]
        lock_passwd         = true
      }]
      ssh_pwauth = false
      disk_setup = {
        "/dev/disk/by-id/virtio-backup-data" = { table_type = "gpt", layout = true, overwrite = false }
      }
      fs_setup = [{
        device = "/dev/disk/by-id/virtio-backup-data-part1", partition = "none", filesystem = "ext4", overwrite = false
      }]
      mounts   = [["/dev/disk/by-id/virtio-backup-data-part1", "/var/lib/postgresql", "ext4", "defaults", "0", "2"]]
      packages = ["postgresql-17", "pgbackrest", "rclone", "curl", "ca-certificates", "cron", "python3"]
      write_files = [
        {
          path = "/etc/foodorder-backup/sources"
          content = "${join("\n", [
            for database, cluster in local.postgresql_databases :
            "${database} c-${yandex_mdb_postgresql_cluster.databases[cluster].id}.rw.mdb.yandexcloud.net"
          ])}\n"
        },
        {
          path    = "/etc/foodorder-backup/photos.env"
          content = "PHOTOS_BUCKET=${yandex_storage_bucket.photos.bucket}\n"
        },
        {
          path = "/etc/foodorder-backup/photo-shards"
          content = "${join("\n", [for shard, pattern in local.photo_shards :
            "${openstack_objectstorage_container_v1.backups[shard].name} ${pattern}"
          ])}\n"
        },
        {
          path    = "/etc/foodorder-backup/pgbackrest.conf"
          content = templatefile("${path.module}/backup/pgbackrest.conf.tftpl", { bucket = openstack_objectstorage_container_v1.backups["postgresql"].name })
        },
        {
          path        = "/usr/local/sbin/foodorder-backup-setup"
          content     = file("${path.module}/backup/setup.py")
          permissions = "0755"
        },
        {
          path        = "/usr/local/bin/foodorder-backup-daily"
          content     = file("${path.module}/backup/daily.py")
          permissions = "0755"
        }
      ]
    })}"
  }

  lifecycle {
    precondition {
      condition     = var.backup_ssh_key != "" && length(var.backup_admin_cidrs) > 0
      error_message = "Для настройки резервного сервера укажите открытый SSH-ключ и адреса администраторов."
    }
  }
}

output "backup_buckets" {
  value = { for key, bucket in openstack_objectstorage_container_v1.backups : key => bucket.name }
}

output "backup_server_ip" {
  value = local.backup_enabled ? yandex_compute_instance.backup[0].network_interface[0].nat_ip_address : null
}

output "backup_photos_service_account" {
  value = local.backup_enabled ? yandex_iam_service_account.backup_photos[0].id : null
}
