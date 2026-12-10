variable "cluster_name" {
  description = "Name of the kind cluster."
  type        = string
  default     = "lab"
}

variable "mysql_image" {
  description = "MySQL image used for the database tier outside Kubernetes."
  type        = string
  default     = "mysql:8.4"
}

variable "writer_node" {
  description = "MySQL node that receives writes. Change it after a failover to repoint the application."
  type        = string
  default     = "mysql-1"

  validation {
    condition     = contains(["mysql-1", "mysql-2"], var.writer_node)
    error_message = "The writer_node value must be mysql-1 or mysql-2."
  }
}

variable "node_image" {
  description = "kindest/node image, pinned by digest (Kubernetes v1.34)."
  type        = string
  default     = "kindest/node:v1.34.0@sha256:7416a61b42b1662ca6ca89f02028ac133a309a2a30ba309614e8ec94d976dc5a"
}
