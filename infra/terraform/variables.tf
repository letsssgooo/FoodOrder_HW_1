variable "folder_id" {
  description = "Каталог Yandex Cloud для выбранного окружения."
  type        = string
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Допустимые окружения: dev и prod."
  }
}

variable "subnet_cidrs" {
  type = map(string)
}

variable "pod_cidr" {
  type = string
}

variable "service_cidr" {
  type = string
}

variable "workers" {
  type = object({
    count_per_zone = number
    cores          = number
    memory_gib     = number
  })
}

variable "data_environment" {
  type = string
}

variable "postgresql_sizes" {
  type = map(object({
    preset                    = string
    disk_gib                  = number
    backup_retain_period_days = number
  }))
}

variable "cache_sizes" {
  type = map(object({
    preset   = string
    disk_gib = number
  }))
}

variable "kafka" {
  type = object({
    preset              = string
    disk_gib            = number
    partitions          = number
    min_insync_replicas = number
    retention_ms        = number
  })
}

variable "kubernetes_api_cidrs" {
  description = "Подсети администраторов для доступа к публичному API Kubernetes. Пустой список оставляет только частный API."
  type        = list(string)
  default     = []
}

variable "postgresql_passwords" {
  description = "Пароли владельцев восьми логических БД по именам БД."
  type        = map(string)
  sensitive   = true
}

variable "cache_passwords" {
  description = "Пароли кэшей menu и tracking."
  type        = map(string)
  sensitive   = true
}

variable "kafka_passwords" {
  description = "Пароли клиентов Kafka orders, payments, delivery и tracking."
  type        = map(string)
  sensitive   = true
}

variable "backup_server" {
  type = object({
    cores      = number
    memory_gib = number
    disk_gib   = number
  })
  default = null
}

variable "backup_admin_cidrs" {
  type    = list(string)
  default = []
}

variable "backup_ssh_key" {
  type    = string
  default = ""
}

variable "backup_postgresql_passwords" {
  description = "Пароли пользователя backup для кластеров PostgreSQL."
  type        = map(string)
  sensitive   = true
  default     = {}
}
