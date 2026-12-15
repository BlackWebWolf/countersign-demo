# Every scenario is a target; `make help` lists them. Plans only: nothing here applies, and every plan runs -lock=false.
.DEFAULT_GOAL := help
SHELL := /bin/bash
SCENARIOS := 01-baseline 02-human-low-risk 03-agent-authored 04-risky-edits 05-context-shift 06-overrides 07-attest-gate-verify 08-report-only

.PHONY: help
help: ## list targets
	@grep -hE '^[a-zA-Z0-9_.-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-22s %s\n", $$1, $$2}'

## setup
.PHONY: tool seed
tool: ## build infra-countersign from IC_REF (default main) of ../infra-countersign via git archive, into .state/
	@bash -c '. scripts/lib.sh && ensure_tool && ensure_stack && infra-countersign version'
seed: ## synthetic "baseline applied" state for scenarios 2-8, from scenario 1's real plans (runs ~1-2 min of plans)
	scenarios/_seed.sh

## scenarios
.PHONY: scenario-01 scenario-02 scenario-03 scenario-04 scenario-05 scenario-06 scenario-07 scenario-08
scenario-01: ## real plans of all four units against the real (empty) state; classify, coverage, gate as a human
	scenarios/01-baseline.sh
scenario-02: ## human-authored tag edit: medium, allowed with no approval
	scenarios/02-human-low-risk.sh
scenario-03: ## the same edit by an agent: needs a human; author, agent and bot approvals refused
	scenarios/03-agent-authored.sh
scenario-04: ## risky edits named by control (EKS.1, EC2.1, ECR.3/4, IAM.7); two humans for critical; stale-branch delete
	scenarios/04-risky-edits.sh
scenario-05: ## the risky change under -context env=staging with severity_shift -1
	scenarios/05-context-shift.sh
scenario-06: ## reasoned, expiring overrides and a scoped disable, in output and attestation
	scenarios/06-overrides.sh
scenario-07: ## keygen, signed attest, gate, verify; tampering, wrong key, re-plan and partial plan sets refused
	scenarios/07-attest-gate-verify.sh
scenario-08: ## report-only markdown MR comment and -decision-out
	scenarios/08-report-only.sh

## walkthrough
.PHONY: walkthrough capture
walkthrough: scenario-01 seed scenario-02 scenario-03 scenario-04 scenario-05 scenario-06 scenario-07 scenario-08 ## all scenarios in order against the real stack (plans run one at a time)
	@echo "walkthrough done"
capture: ## re-run every scenario and refresh its sanitised .expected.txt (fails if a real value would leak)
	scenarios/_capture.sh 01-baseline
	scenarios/_seed.sh
	for n in $(filter-out 01-baseline,$(SCENARIOS)); do scenarios/_capture.sh $$n || exit 1; done
