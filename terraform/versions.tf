terraform {
  required_version = ">= 1.6"
  required_providers {
    docker = { source = "kreuzwerker/docker", version = "~> 3.9" }
    helm   = { source = "hashicorp/helm", version = "~> 2.17" }
    random = { source = "hashicorp/random", version = "~> 3.7" }
    local  = { source = "hashicorp/local", version = "~> 2.5" }
  }
}

provider "docker" {}

# Terraform runs inside the toolbox container on the "kind" Docker network, so
# it uses the internal kubeconfig (API server reached by container name). The
# file is written by terraform_data.cluster and only read when Helm needs it.
provider "helm" {
  kubernetes {
    config_path = local.kubeconfig_inside
  }
}
