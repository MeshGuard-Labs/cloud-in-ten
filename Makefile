# Put a jar on EC2 behind an ALB in one command.
#
#   make ec2-up                                # package ../simple-springboot, upload, apply
#   make ec2-up EC2_JAR=build/app.jar          # skip the build, upload this jar
#   make ec2-apply                             # apply with terraform.tfvars as-is
#   make ec2-plan | make ec2-url | make ec2-destroy
#
# Needs terraform and awscli, with credentials that can create VPC / ELB / EC2 /
# Auto Scaling / S3 / IAM / CloudWatch / SNS resources.

SHELL := /bin/bash

EC2 := terraform -chdir=terraform

# Where the jar comes from. Both paths may be absolute or relative to this
# Makefile; ec2-up turns whichever it ends up with into an absolute path before
# handing it to Terraform.
#   EC2_APP_DIR  Maven project to package when no jar is given
#   EC2_JAR      jar to upload; empty means "use target/*.jar in EC2_APP_DIR"
EC2_APP_DIR ?= ../simple-springboot
EC2_JAR     ?=
MVN         ?= mvn

.PHONY: help init fmt validate ec2-up ec2-apply ec2-plan ec2-url ec2-destroy

help: ## Show this help
	@grep -E '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | column -t -s "$$(printf '\t')"

init: ## Download providers
	$(EC2) init -input=false

fmt: ## Format the HCL
	$(EC2) fmt -recursive

validate: init ## terraform validate
	$(EC2) validate

ec2-up: ## Package the jar if needed, then one apply uploads it and builds the stack
	$(EC2) init -input=false
	@set -euo pipefail; \
	  jar="$(EC2_JAR)"; \
	  if [ -z "$$jar" ]; then \
	    test -d "$(EC2_APP_DIR)" || { echo "no app at $(EC2_APP_DIR); pass EC2_APP_DIR=<path> or EC2_JAR=<path>"; exit 1; }; \
	    echo "packaging $(EC2_APP_DIR)"; \
	    ( cd "$(EC2_APP_DIR)" && $(MVN) -B -q -DskipTests package ); \
	    jar=$$(ls -t "$(EC2_APP_DIR)"/target/*.jar 2>/dev/null | grep -v '\.original$$' | head -1); \
	  fi; \
	  test -n "$$jar" && test -f "$$jar" || { echo "no jar at '$$jar'; pass EC2_JAR=<path to the fat jar>"; exit 1; }; \
	  jar=$$(cd "$$(dirname "$$jar")" && pwd -P)/$$(basename "$$jar"); \
	  echo "uploading $$jar"; \
	  $(EC2) apply -auto-approve -var="jar_path=$$jar"
	@echo "url: $$($(EC2) output -raw url)"

ec2-apply: ## apply using terraform.tfvars as-is; no -var, so jar_path comes from the file
	$(EC2) init -input=false
	$(EC2) apply -auto-approve

ec2-plan: ## terraform plan for the stack, with the jar from EC2_JAR when set
	$(EC2) init -input=false
	$(EC2) plan $(if $(EC2_JAR),-var="jar_path=$(abspath $(EC2_JAR))")

ec2-url: ## Print the public URL
	@$(EC2) output -raw url; echo

ec2-destroy: ## Tear the whole stack down
	$(EC2) destroy -auto-approve
