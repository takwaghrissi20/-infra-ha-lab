# Database tier outside Kubernetes, the way it often stays on bare metal:
# two MySQL 8.4 nodes with GTID enabled. Replication itself is configured by
# Ansible (see ../ansible); Terraform only provides the machines.
locals {
  mysql_nodes = {
    "mysql-1" = { server_id = 1 }
    "mysql-2" = { server_id = 2 }
  }
}

resource "random_password" "mysql" {
  for_each = toset(["root", "replication", "app", "exporter"])
  length   = 24
  special  = false
}

resource "docker_image" "mysql" {
  name         = var.mysql_image
  keep_locally = true
}

resource "docker_volume" "mysql" {
  for_each = local.mysql_nodes
  name     = "${var.cluster_name}-${each.key}-data"
}

resource "docker_container" "mysql" {
  for_each = local.mysql_nodes

  name     = each.key
  hostname = each.key
  image    = docker_image.mysql.image_id
  restart  = "unless-stopped"

  env = ["MYSQL_ROOT_PASSWORD=${random_password.mysql["root"].result}"]

  command = [
    "--server-id=${each.value.server_id}",
    "--log-bin=mysql-bin",
    "--gtid-mode=ON",
    "--enforce-gtid-consistency=ON",
    "--report-host=${each.key}",
  ]

  # Same network as the kind nodes: pods reach MySQL, and so does Ansible.
  networks_advanced {
    name = "kind"
  }

  volumes {
    volume_name    = docker_volume.mysql[each.key].name
    container_path = "/var/lib/mysql"
  }

  healthcheck {
    test     = ["CMD-SHELL", "mysqladmin ping -h 127.0.0.1 -uroot -p\"$MYSQL_ROOT_PASSWORD\" --silent"]
    interval = "5s"
    timeout  = "3s"
    retries  = 20
  }

  depends_on = [terraform_data.cluster]
}

locals {
  mysql_ip    = { for k, c in docker_container.mysql : k => c.network_data[0].ip_address }
  reader_node = var.writer_node == "mysql-1" ? "mysql-2" : "mysql-1"
}

# Inventory and credentials for Ansible. Written with 0600 and git-ignored;
# in production these would come from Vault or SOPS instead of a local file.
resource "local_sensitive_file" "ansible_inventory" {
  filename        = "${path.module}/../ansible/inventory/generated.yml"
  file_permission = "0600"
  content = yamlencode({
    all = {
      vars = {
        mysql_root_password        = random_password.mysql["root"].result
        mysql_replication_password = random_password.mysql["replication"].result
        mysql_app_password         = random_password.mysql["app"].result
        mysql_exporter_password    = random_password.mysql["exporter"].result
      }
      children = {
        mysql_primary  = { hosts = { (var.writer_node) = {} } }
        mysql_replicas = { hosts = { (local.reader_node) = {} } }
      }
    }
  })
}
