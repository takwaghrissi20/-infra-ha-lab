# Build the API image and load it into the kind nodes. The tag is a hash of
# the source, so any code change triggers a new build and a rolling update.
locals {
  app_dir   = abspath("${path.module}/../app")
  app_files = sort(fileset(local.app_dir, "{Dockerfile,requirements.txt,*.py}"))
  app_hash  = substr(sha1(join("", [for f in local.app_files : filesha1("${local.app_dir}/${f}")])), 0, 12)
  app_image = "hybrid-infra-lab/api:${local.app_hash}"

  # The Helm provider does not notice edits to a local chart; feeding it a
  # hash of the chart files makes every change trigger an upgrade.
  chart_dir  = abspath("${path.module}/../helm/api")
  chart_hash = sha1(join("", [for f in sort(fileset(local.chart_dir, "**")) : filesha1("${local.chart_dir}/${f}")]))
}

resource "terraform_data" "app_image" {
  triggers_replace = [local.app_image, terraform_data.cluster.id]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = "docker build -q -t ${local.app_image} ${local.app_dir} && kind load docker-image ${local.app_image} --name ${var.cluster_name}"
  }
}

resource "helm_release" "api" {
  name             = "api"
  chart            = "${path.module}/../helm/api"
  namespace        = "app"
  create_namespace = true
  # Pods only turn Ready once Ansible has created the MySQL users, so do not
  # block the apply on it: the readiness probe handles the ordering.
  wait = false

  values = [yamlencode({
    image     = { repository = "hybrid-infra-lab/api", tag = local.app_hash }
    chartHash = local.chart_hash
    mysql = {
      writerIP = local.mysql_ip[var.writer_node]
      readerIP = local.mysql_ip[local.reader_node]
    }
  })]

  set_sensitive {
    name  = "mysql.password"
    value = random_password.mysql["app"].result
  }

  depends_on = [terraform_data.app_image, helm_release.monitoring]
}
