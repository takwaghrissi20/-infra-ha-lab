# Kubernetes tier, created with the kind CLI shipped in the toolbox (pinned
# version and node image). Terraform owns its lifecycle: created on apply,
# recreated when the cluster config changes, deleted on destroy.
locals {
  kind_config        = abspath("${path.module}/kind-cluster.yaml")
  kubeconfig_dir     = abspath("${path.module}/../.kube")
  kubeconfig_inside  = "${local.kubeconfig_dir}/internal" # for tools on the kind network
  kubeconfig_on_host = "${local.kubeconfig_dir}/config"   # for kubectl on the host
}

resource "terraform_data" "cluster" {
  input = {
    name        = var.cluster_name
    node_image  = var.node_image
    config_hash = filesha1(local.kind_config)
  }

  provisioner "local-exec" {
    command     = <<-EOT
      set -e
      kind get clusters | grep -qx '${var.cluster_name}' || \
        kind create cluster --name '${var.cluster_name}' --image '${var.node_image}' \
          --config '${local.kind_config}' --wait 180s
      mkdir -p '${local.kubeconfig_dir}'
      kind get kubeconfig --internal --name '${var.cluster_name}' > '${local.kubeconfig_inside}'
      kind get kubeconfig --name '${var.cluster_name}' > '${local.kubeconfig_on_host}'
    EOT
    interpreter = ["/bin/bash", "-c"]
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "kind delete cluster --name '${self.input.name}'"
    interpreter = ["/bin/bash", "-c"]
  }
}
