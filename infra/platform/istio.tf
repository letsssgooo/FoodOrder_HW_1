locals {
  istio_repository = "https://blob.istio.io/istio-release/charts"
  istio_version    = "1.32.1"

  istio_resources = {
    requests = {
      cpu    = "250m"
      memory = "256Mi"
    }
  }

  istio_base_values = {
    defaultRevision = "default"
  }

  istiod_values = {
    autoscaleEnabled = false
    replicaCount     = var.istio_replicas
    resources        = local.istio_resources
    topologySpreadConstraints = [{
      maxSkew           = 1
      topologyKey       = "topology.kubernetes.io/zone"
      whenUnsatisfiable = "DoNotSchedule"
      labelSelector     = { matchLabels = { app = "istiod" } }
    }]
  }

  istio_gateway_values = {
    autoscaling  = { enabled = false }
    replicaCount = var.istio_replicas
    resources    = local.istio_resources
    podAnnotations = {
      "sidecar.istio.io/statsHistogramBuckets" = jsonencode({
        istio_request_duration_milliseconds = [0.5, 1, 5, 10, 25, 50, 100, 250, 500, 600, 1000, 2500, 5000, 10000, 30000, 60000, 300000, 600000, 1800000, 3600000]
      })
    }
    topologySpreadConstraints = [{
      maxSkew           = 1
      topologyKey       = "topology.kubernetes.io/zone"
      whenUnsatisfiable = "DoNotSchedule"
      labelSelector     = { matchLabels = { app = "istio-ingressgateway" } }
    }]
    service = {
      type           = "LoadBalancer"
      loadBalancerIP = var.gateway_public_ip
      ports = [{
        name       = "http2"
        protocol   = "TCP"
        port       = 80
        targetPort = 80
        nodePort   = 30080
      }]
    }
  }
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  chart            = "base"
  repository       = local.istio_repository
  version          = local.istio_version
  namespace        = "istio-system"
  create_namespace = true
  values           = [yamlencode(local.istio_base_values)]
}

resource "helm_release" "istiod" {
  name       = "istiod"
  chart      = "istiod"
  repository = local.istio_repository
  version    = local.istio_version
  namespace  = "istio-system"
  values     = [yamlencode(local.istiod_values)]

  depends_on = [helm_release.istio_base]
}

resource "helm_release" "istio_gateway" {
  name             = "istio-ingressgateway"
  chart            = "gateway"
  repository       = local.istio_repository
  version          = local.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  values           = [yamlencode(local.istio_gateway_values)]

  depends_on = [helm_release.istiod]
}
