# Rancher RKE2 lab cluster on QEMU (Ubuntu 24.04 cloud image), backed by a
# third VM running Nexus 3 as the shared repository manager for the cluster
# (containerd pulls + the pinned RKE2 tarball both flow through it).
#
# Requires the root toolchain install first:
#   make install-root      # sudo, interactive password
#   make seed disks        # one-shot per-VM setup
#
# Common workflows:
#   make vm-start   → bring the cluster up (headless)
#   make ssh-server → open a shell in the server VM
#   make converge   → run the RKE2 playbook (site.yml)
#   make check      → serverspec state checks against all three VMs
#   make lint       → ansible-lint over the vendored rke2-ansible tree
#   make terraform-validate → validate the production-shape mock (no apply)
#   make vm-stop    → stop the VMs
#   make vm-teardown → stop + wipe everything (keeps the base image)

SHELL := /bin/bash
.DEFAULT_GOAL := help

RKE2_DIR      := rke2-ansible
INVENTORY     := inventory/hosts.yml
SERVER_PORT   := 10022
AGENT_PORT    := 10023
NEXUS_SSH_PORT := 10024
NEXUS_PORT    := 8081
NEXUS_ADMIN_PASSWORD ?= admin123
SSH_KEY       := $(HOME)/.ssh/id_ed25519
SSH_OPTS      := -i $(SSH_KEY) -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null

.PHONY: help
help: ## list targets
	@printf '\n\033[1mTargets:\033[0m\n'
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@printf '\nUse: make <target>   (e.g. make vm-start)\n'

## ---------- setup ----------

.PHONY: install-root
install-root: ## install root toolchain (sudo; interactive password)
	sudo bash scripts/install-as-root.sh

.PHONY: preflight
preflight: ## run preflight checks (tools, base image, ports, disk)
	bash scripts/preflight.sh

.PHONY: seed
seed: ## build per-VM cloud-init seed ISOs
	bash scripts/generate-seed.sh nexus nexus-vm 192.168.123.20 52:54:00:aa:bb:20 52:54:00:99:01:20 nexus
	bash scripts/generate-seed.sh server rke2-server 192.168.123.10 52:54:00:aa:bb:10 52:54:00:99:01:10
	bash scripts/generate-seed.sh agent  rke2-agent 192.168.123.11 52:54:00:aa:bb:11 52:54:00:99:01:11

.PHONY: disks
disks: ## create per-VM qcow2 disks (idempotent)
	bash scripts/create-disks.sh

.PHONY: inventory
inventory: ## regenerate the Ansible inventory + group vars
	bash scripts/gen-inventory.sh

.PHONY: vm-bootstrap
vm-bootstrap: inventory seed disks ## seed + disks + inventory; makes the VMs launchable
	@echo "VMs are launchable. Next: make vm-start (nexus first, then the cluster)"

## ---------- VM lifecycle ----------

.PHONY: vm-start
vm-start: ## launch all three VMs (headless, nexus first, then server, then agent)
	bash scripts/vm-start.sh

.PHONY: vm-stop
vm-stop: ## stop all three VMs gracefully (cluster down first, then nexus)
	bash scripts/vm-stop.sh

.PHONY: vm-status
vm-status: ## show VM/port status
	bash scripts/vm-status.sh

.PHONY: vm-teardown
vm-teardown: ## stop + wipe VMs, disks, seeds, logs (keeps base image)
	bash scripts/teardown-vms.sh

.PHONY: vm-teardown-wipe-base
vm-teardown-wipe-base: ## same + also wipe the downloaded base image
	bash scripts/teardown-vms.sh --wipe-base

## ---------- access ----------

.PHONY: ssh-server
ssh-server: ## shell into the server VM
	ssh $(SSH_OPTS) -p $(SERVER_PORT) ubuntu@127.0.0.1

.PHONY: ssh-agent
ssh-agent: ## shell into the agent VM
	ssh $(SSH_OPTS) -p $(AGENT_PORT) ubuntu@127.0.0.1

.PHONY: ssh-nexus
ssh-nexus: ## shell into the nexus VM
	ssh $(SSH_OPTS) -p $(NEXUS_SSH_PORT) ubuntu@127.0.0.1

.PHONY: kubectl-setup
kubectl-setup: ## set up kubectl for the ubuntu user (server VM)
	bash scripts/setup-kubectl.sh

## ---------- lint & git ----------

.PHONY: lint
lint: ## run ansible-lint over the vendored rke2-ansible tree (same check the pre-commit hook enforces)
	cd $(RKE2_DIR) && ansible-lint .

.PHONY: pre-commit
pre-commit: ## run every pre-commit hook against the whole repo (what the commit hook enforces)
	pre-commit run --all-files

.PHONY: terraform-validate
terraform-validate: ## validate the production-shape mock (init + validate + fmt, offline-safe except for the init download)
	cd terraform && terraform init -backend=false -input=false \
		&& terraform validate \
		&& terraform fmt -check -recursive -diff

## ---------- automation ----------

.PHONY: converge
converge: inventory disks ## run the RKE2 playbook (site.yml) against the cluster
	cd $(RKE2_DIR) && ansible-playbook -i $(CURDIR)/$(INVENTORY) site.yml -b $(EXTRA_ARGS) && bash $(CURDIR)/scripts/setup-kubectl.sh

.PHONY: converge-tags
converge-tags: inventory disks ## converge with tags, e.g. make converge-tags EXTRA_ARGS="--tags cis"
	cd $(RKE2_DIR) && ansible-playbook -i $(CURDIR)/$(INVENTORY) site.yml -b $(EXTRA_ARGS) && bash $(CURDIR)/scripts/setup-kubectl.sh

.PHONY: deps
deps: ## install the vendored serverspec gems (first-time setup)
	bundle install

.PHONY: check
check: deps ## run Serverspec state checks (all three VMs)
	SERVERSPEC_HOST=127.0.0.1 SERVERSPEC_PORT=$(NEXUS_SSH_PORT) SERVERSPEC_KEY=$(SSH_KEY) NEXUS_PORT=$(NEXUS_PORT) NEXUS_ADMIN_PASSWORD=$(NEXUS_ADMIN_PASSWORD) bundle exec rspec spec/nexus.rb
	SERVERSPEC_HOST=127.0.0.1 SERVERSPEC_PORT=$(SERVER_PORT) SERVERSPEC_KEY=$(SSH_KEY) bundle exec rspec spec/server.rb
	SERVERSPEC_HOST=127.0.0.1 SERVERSPEC_PORT=$(AGENT_PORT)  SERVERSPEC_KEY=$(SSH_KEY) bundle exec rspec spec/agent.rb

.PHONY: verify
verify: ## confirm kubectl works from the server VM (root)
	ssh $(SSH_OPTS) -p $(SERVER_PORT) ubuntu@127.0.0.1 "sudo cat /var/lib/rancher/rke2/server/node-token 2>/dev/null; sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml get nodes -o wide; echo \\====; sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml get nodes -L kubernetes.io/hostname"

## ---------- tmux lab tool ----------

# Console command run in the tmux tab's bottom pane. Override on the
# command line, e.g.: make tmux-lab CONSOLE_CMD="make converge 2>&1"
CONSOLE_CMD ?= make check 2>&1

.PHONY: tmux-lab
tmux-lab: ## open a tmux tab with the nodes over ssh + a live console pane
	bash scripts/tmux-lab.sh "$(CONSOLE_CMD)"

## ---------- maintenance ----------

.PHONY: clean
clean: ## remove logs, pidfiles, sockets (keep VMs + disks)
	rm -rf .run logs
	@echo "cleaned: .run, logs"

.PHONY: clean-all
clean-all: ## stop + wipe everything (alias for vm-teardown)
	bash scripts/teardown-vms.sh
