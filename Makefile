AGENT_REPO    := localhost:5001/policy-demo/trader-agent
AGENT_IMAGE   := $(AGENT_REPO):latest
MCP_IMAGE     := localhost:5001/policy-demo/trade-mcp-server:latest
ATESPACE      := policy-demo
ACTOR         := trader-01
SUBSTRATE_DIR ?= ../substrate
WORKER_IMAGE  ?=

.PHONY: build-push resolve-worker-image resolve-agent-image render-manifests deploy publish-policy test-allow test-deny logs-opa teardown

build-push:
	docker build -f workload/Dockerfile -t $(AGENT_IMAGE) .
	docker push $(AGENT_IMAGE)
	docker build -f mock-mcp/Dockerfile -t $(MCP_IMAGE) .
	docker push $(MCP_IMAGE)

resolve-worker-image:
	@if [ -n "$(WORKER_IMAGE)" ]; then \
		echo "$(WORKER_IMAGE)"; \
	else \
		IMG=$$(kubectl get workerpool -A -o jsonpath='{.items[?(@.spec.sandboxClasses[0].name=="gvisor")].spec.workerImage}' | awk '{print $$1}'); \
		if [ -z "$$IMG" ]; then \
			IMG=$$(cd "$(SUBSTRATE_DIR)" && ATE_INSTALL_KIND=true go run ./cmd/ate-setup publish worker-images | sed -n 's/^ateworker-gvisor: //p'); \
		fi; \
		echo "$$IMG"; \
	fi

resolve-agent-image:
	@DIGEST=$$(docker inspect --format='{{range .RepoDigests}}{{println .}}{{end}}' $(AGENT_IMAGE) 2>/dev/null | grep '^$(AGENT_REPO)@sha256:' | head -n 1); \
	if [ -z "$$DIGEST" ]; then \
		SHA=$$(curl -fsSI \
			-H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json' \
			http://localhost:5001/v2/policy-demo/trader-agent/manifests/latest | awk 'tolower($$1)=="docker-content-digest:" {sub(/\r$$/, "", $$2); print $$2}'); \
		if [ -n "$$SHA" ]; then DIGEST="$(AGENT_REPO)@$$SHA"; fi; \
	fi; \
	echo "$$DIGEST"

render-manifests:
	@WIMG=$$($(MAKE) -s resolve-worker-image); \
	AIMG=$$($(MAKE) -s resolve-agent-image); \
	echo "Worker image: $$WIMG"; \
	echo "Agent image:  $$AIMG"; \
	sed "s|__WORKER_IMAGE__|$$WIMG|g" manifests/workerpool.yaml.tmpl > manifests/workerpool.yaml; \
	sed "s|__AGENT_IMAGE__|$$AIMG|g" manifests/trader-agent-template.yaml.tmpl > manifests/trader-agent-template.yaml

deploy: build-push render-manifests
	kubectl apply -f manifests/policy-plane.yaml
	kubectl apply -f manifests/workerpool.yaml
	kubectl -n $(ATESPACE) rollout status deployment/policy-workers --timeout=180s
	kubectl -n $(ATESPACE) rollout status deployment/opa-pdp --timeout=120s
	kubectl -n $(ATESPACE) rollout status deployment/agentgateway --timeout=120s
	kubectl -n $(ATESPACE) rollout status deployment/trade-mcp-server --timeout=120s
	kubectl ate create atespace $(ATESPACE) || true
	kubectl ate create actor-template -f manifests/trader-agent-template.yaml || true
	@echo "Waiting for Golden Snapshot..."
	@until kubectl ate get actor-templates -a $(ATESPACE) | awk 'NR>1 && $$2=="trader-agent" && $$3!="" && $$3!="DISABLED" {found=1} END{exit !found}'; do sleep 2; done
	kubectl ate create actor $(ACTOR) -a $(ATESPACE) --template trader-agent || true
	kubectl ate create egress-policy $(ACTOR) -a $(ATESPACE) -f manifests/egress-policy.yaml || \
		echo "EgressPolicy already exists (delete and recreate to update)."

publish-policy:
	./scripts/gitops-publish.sh

test-allow:
	@kubectl ate proxy actor $(ACTOR) 18080:80 -a $(ATESPACE) >/dev/null 2>&1 & \
	PID=$$!; sleep 2; \
	curl -i -s -X POST http://127.0.0.1:18080/execute-trade \
		-H 'Content-Type: application/json' \
		-d '{"tool":"create_trade_draft","symbol":"AAPL","notional_usd":25000}'; echo ""; \
	kill $$PID 2>/dev/null || true

test-deny:
	@kubectl ate proxy actor $(ACTOR) 18081:80 -a $(ATESPACE) >/dev/null 2>&1 & \
	PID=$$!; sleep 2; \
	curl -i -s -X POST http://127.0.0.1:18081/execute-trade \
		-H 'Content-Type: application/json' \
		-d '{"tool":"create_trade_draft","symbol":"AAPL","notional_usd":100000}'; echo ""; \
	kill $$PID 2>/dev/null || true

logs-opa:
	kubectl -n $(ATESPACE) logs deployment/opa-pdp --tail=30 | grep '"decision_id"' || \
		kubectl -n $(ATESPACE) logs deployment/opa-pdp --tail=30

teardown:
	kubectl ate delete egress-policy $(ACTOR) -a $(ATESPACE) || true
	kubectl ate delete actor $(ACTOR) -a $(ATESPACE) || true
	kubectl ate delete actor-template trader-agent -a $(ATESPACE) || true
	kubectl ate delete atespace $(ATESPACE) || true
	kubectl delete -f manifests/workerpool.yaml --ignore-not-found
	kubectl delete -f manifests/policy-plane.yaml --ignore-not-found
