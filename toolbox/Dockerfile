# Every tool the lab needs, pinned, in one image: the only host requirement is Docker.
FROM hashicorp/terraform:1.14 AS terraform
FROM alpine/helm:3.19.0 AS helm
FROM docker:28-cli AS dockercli
FROM ghcr.io/yannh/kubeconform:v0.7.0 AS kubeconform

FROM python:3.12-slim
ARG KUBECTL_VERSION=v1.34.2
ARG KIND_VERSION=v0.30.0
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates make jq git \
 && rm -rf /var/lib/apt/lists/* \
 && curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
 && curl -fsSLo /usr/local/bin/kind "https://kind.sigs.k8s.io/dl/${KIND_VERSION}/kind-linux-amd64" \
 && chmod +x /usr/local/bin/kubectl /usr/local/bin/kind
COPY --from=terraform /bin/terraform /usr/local/bin/terraform
COPY --from=helm /usr/bin/helm /usr/local/bin/helm
COPY --from=dockercli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=kubeconform /kubeconform /usr/local/bin/kubeconform
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt \
 && ansible-galaxy collection install community.mysql:==3.13.0
# Provider plugins live in a named volume, not in the bind-mounted repo.
ENV TF_DATA_DIR=/root/.tfdata ANSIBLE_FORCE_COLOR=1
WORKDIR /workspace
