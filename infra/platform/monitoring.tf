resource "helm_release" "monitoring" {
  name             = "monitoring"
  chart            = "kube-prometheus-stack"
  repository       = "https://prometheus-community.github.io/helm-charts"
  version          = "96.2.1"
  namespace        = "monitoring"
  create_namespace = true
  values           = [file("${path.module}/${var.monitoring_values_file}")]
}
