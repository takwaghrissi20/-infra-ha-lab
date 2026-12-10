# Runs inside the toolbox container (see scripts/lab.sh / scripts/lab.ps1).
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

CLUSTER      ?= lab
TF           := terraform -chdir=terraform
KUBECONFIG_INTERNAL := .kube/internal
KUBECTL      := kubectl --kubeconfig $(KUBECONFIG_INTERNAL)
PLAYBOOK     := ANSIBLE_CONFIG=$(CURDIR)/ansible/ansible.cfg ansible-playbook
API          := http://$(CLUSTER)-control-plane:30080

help: ## List the targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

up: infra configure smoke status ## Build everything from scratch and check it works

infra: ## Terraform: kind cluster, MySQL nodes, monitoring stack, API release
	$(TF) init -input=false
	$(TF) apply -auto-approve -input=false

restart: infra smoke ## After a Docker Desktop restart: refresh the MySQL IPs in the release, then test

configure: ## Ansible: MySQL replication, users, end-to-end replication check
	cd ansible && $(PLAYBOOK) playbooks/site.yml

$(KUBECONFIG_INTERNAL):
	@mkdir -p .kube && kind get kubeconfig --internal --name $(CLUSTER) > $@

smoke: $(KUBECONFIG_INTERNAL) ## Wait for the API and test write -> replica -> cache
	$(KUBECTL) -n app rollout status deploy/api --timeout=300s
	@echo "--- POST /notes (primary)"; curl -fsS -X POST $(API)/notes -H 'content-type: application/json' -d '{"text":"smoke test"}'; echo
	@sleep 1
	@echo "--- GET /notes (replica)";  curl -fsS $(API)/notes | jq -c '{source, count: (.notes | length)}'
	@echo "--- GET /notes (cache)";    curl -fsS $(API)/notes | jq -c '{source, count: (.notes | length)}'
	@echo "--- GET /readyz";           curl -fsS $(API)/readyz | jq -c .

status: $(KUBECONFIG_INTERNAL) ## Show pods and URLs
	$(KUBECTL) get pods -n app -o wide
	$(KUBECTL) get pods -n monitoring
	$(TF) output
	@echo "Grafana admin password: $$($(TF) output -raw grafana_admin_password)"

failover: ## Ansible: promote the replica (planned failover)
	cd ansible && $(PLAYBOOK) playbooks/failover.yml

failover-finish: ## Repoint the app to WRITER and rebuild replication (make failover-finish WRITER=mysql-2)
	@test -n "$(WRITER)" || (echo "usage: make failover-finish WRITER=mysql-2" && exit 1)
	echo 'writer_node = "$(WRITER)"' > terraform/writer.auto.tfvars
	$(TF) apply -auto-approve -input=false
	cd ansible && $(PLAYBOOK) playbooks/site.yml
	$(MAKE) smoke

lint: ## Same checks as the CI
	terraform fmt -check -recursive terraform
	$(TF) init -backend=false -input=false >/dev/null && $(TF) validate
	cd ansible && ANSIBLE_CONFIG=$(CURDIR)/ansible/ansible.cfg ansible-lint playbooks
	helm lint helm/api
	helm template api helm/api | kubeconform -strict -summary -ignore-missing-schemas

down: ## Destroy everything
	$(TF) destroy -auto-approve -input=false
	rm -f $(KUBECONFIG_INTERNAL) terraform/writer.auto.tfvars

.PHONY: help up restart infra configure smoke status failover failover-finish lint down
