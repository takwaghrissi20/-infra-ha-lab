output "api_url" {
  value = "http://localhost:8088"
}

output "grafana_url" {
  value = "http://localhost:3000 (user: admin)"
}

output "prometheus_url" {
  value = "http://localhost:9090"
}

output "grafana_admin_password" {
  value     = random_password.grafana_admin.result
  sensitive = true
}

output "mysql_nodes" {
  value = { for k, ip in local.mysql_ip : k => "${ip} (${k == var.writer_node ? "writer" : "reader"})" }
}
