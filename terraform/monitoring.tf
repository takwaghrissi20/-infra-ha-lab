resource "random_password" "grafana_admin" {
  length  = 20
  special = false
}

resource "helm_release" "monitoring" {
  name             = "kube-prometheus-stack"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "94.7.1"
  namespace        = "monitoring"
  create_namespace = true
  # The CRDs (ServiceMonitor, PrometheusRule) exist as soon as the chart is
  # installed; waiting for every image pull only slows down slow connections.
  wait       = false
  depends_on = [terraform_data.cluster]

  values = [yamlencode({
    # Control-plane components are not scrapeable in kind; skip the noise.
    kubeEtcd              = { enabled = false }
    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeProxy             = { enabled = false }

    prometheus = {
      service = { type = "NodePort", nodePort = 30090 }
      prometheusSpec = {
        # Pick up ServiceMonitors and rules from every namespace.
        serviceMonitorSelectorNilUsesHelmValues = false
        podMonitorSelectorNilUsesHelmValues     = false
        ruleSelectorNilUsesHelmValues           = false
        retention                               = "2d"
        resources                               = { requests = { cpu = "100m", memory = "400Mi" } }
      }
    }

    alertmanager = {
      alertmanagerSpec = { resources = { requests = { cpu = "10m", memory = "32Mi" } } }
    }

    grafana = {
      adminPassword = random_password.grafana_admin.result
      service       = { type = "NodePort", nodePort = 30300 }
      sidecar = {
        dashboards = { enabled = true, searchNamespace = "ALL" }
      }
    }
  })]
}

# One mysqld_exporter per database node, scraped through a ServiceMonitor.
resource "helm_release" "mysql_exporter" {
  for_each = local.mysql_nodes

  name       = "mysqld-exporter-${each.key}"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "prometheus-mysql-exporter"
  version    = "2.17.1"
  namespace  = "monitoring"

  values = [yamlencode({
    mysql = {
      host = local.mysql_ip[each.key]
      port = 3306
      user = "exporter"
    }
    # slave_status runs SHOW SLAVE STATUS, removed in MySQL 8.4: it "succeeds"
    # with no metrics. Measure replication with the heartbeat table instead.
    collectors = {
      slave_status         = false
      heartbeat            = true
      "heartbeat.database" = "heartbeat"
      "heartbeat.table"    = "heartbeat"
    }
    serviceMonitor = {
      enabled = true
      # Show "mysql-1" / "mysql-2" in Prometheus instead of a pod IP.
      relabelings = [{
        targetLabel = "instance"
        replacement = each.key
      }]
    }
  })]

  set_sensitive {
    name  = "mysql.pass"
    value = random_password.mysql["exporter"].result
  }

  depends_on = [helm_release.monitoring]
}
