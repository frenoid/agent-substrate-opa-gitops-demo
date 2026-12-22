# Agent Substrate + OPA GitOps Policy Plane Demo

Companion showcase repository for Linkedin article: [Stop Writing Guardrails in System Prompts: A GitOps Policy Plane for AI Agents](https://www.linkedin.com/pulse/stop-writing-guardrails-system-prompts-gitops-policy-plane-norman-lim-ybitc/)

This repository demonstrates how to enforce deterministic, out-of-band governance for autonomous AI agents running on **Agent Substrate** using **Open Policy Agent (OPA)**, **`agentgateway`**, and a local **GitOps policy delivery loop** on `kind`.

## Architecture

Policy evaluation never runs inside the untrusted Actor sandbox. Instead, governance is split across four out-of-band components:

| Role | Component in This Demo | Responsibility |
| :--- | :--- | :--- |
| **PAP** *(Policy Administration Point)* | Git + `scripts/gitops-publish.sh` + `bundle-server` | Authors, unit-tests (`opa test`), builds, and publishes Rego bundles stamped with the Git commit SHA. |
| **PDP** *(Policy Decision Point)* | `opa-pdp` (`openpolicyagent/opa:latest-envoy`) | Polls versioned Rego bundles every 5s, evaluates `ext_authz` gRPC queries in memory, and emits structured JSON Decision Logs. |
| **PEP** *(Policy Enforcement Point)* | `atenet-egress` + `agentgateway` | Traps all Actor egress via `nftables`/`atunnel`, enforces default-deny `EgressPolicy`, parses MCP JSON payloads, and calls OPA fail-closed (`failureMode: deny`). |
| **PIP** *(Policy Information Point)* | Agent Substrate `actorJwt` | Cryptographically verified Actor identity (`sub`, `actor.ate.dev.atespace`) injected out-of-band by `atenet-egress`, overwriting any spoofed headers from the Actor. |

## Prerequisites

1. A local `kind` cluster with **Agent Substrate** installed per the [official Quickstart](https://ate.dev/docs/get-started/quickstart/) (`ATE_INSTALL_KIND=true`, `ate-system` running, `kubectl-ate` on your `PATH`, and local container registry on `localhost:5001`).
2. Local tools: `docker`, `kubectl`, `make`, `git`, and the [`opa` CLI](https://www.openpolicyagent.org/docs/latest/#running-opa).

## Repository Structure

```text
agent-substrate-opa-gitops-demo/
├── Makefile
├── go.mod
├── policies/
│   └── agent/
│       ├── authz.rego                  # OPA Rego v1 policy for MCP tools & actorJwt claims
│       └── authz_test.rego             # Automated unit tests run before every bundle publish
├── scripts/
│   └── gitops-publish.sh               # Local GitOps loop: opa test -> opa build -> publish
├── manifests/
│   ├── policy-plane.yaml               # Bundle Server (PAP), OPA (PDP), agentgateway (PEP), Mock MCP Server
│   ├── workerpool.yaml.tmpl            # Digest-resolved gVisor WorkerPool CRD
│   ├── trader-agent-template.yaml.tmpl # Digest-pinned ActorTemplate
│   └── egress-policy.yaml              # Default-deny EgressPolicy allowing only agentgateway + actorJwt injection
├── workload/
│   ├── Dockerfile
│   └── main.go                         # Untrusted Actor simulating prompt-injected trade drafts + header spoofing
└── mock-mcp/
    ├── Dockerfile
    └── main.go                         # Protected Mock MCP JSON-RPC server
```

## Quickstart Walkthrough

### 1. Deploy the Policy Plane, Agent, and Egress Binding

```bash
git clone https://github.com/frenoid/agent-substrate-opa-gitops-demo.git
cd agent-substrate-opa-gitops-demo

# Build & push images, deploy PAP/PDP/PEP/MCP, WorkerPool, ActorTemplate, Actor, and EgressPolicy
make deploy SUBSTRATE_DIR=../substrate
```

### 2. Run Rego Unit Tests & Publish the Initial Policy Bundle

```bash
make publish-policy
```

This runs `opa test policies/ -v`, compiles `agent-policy.tar.gz` stamped with your current Git commit SHA, and publishes it to the in-cluster `bundle-server`. OPA (`opa-pdp`) polls and loads the bundle within 5 seconds.

### 3. Test Allowed vs. Prompt-Injected Tool Calls

The initial Rego policy caps `create_trade_draft` at **`$50,000`**:

```bash
# Compliant ($25,000 <= $50,000) -> 200 OK from trade-mcp-server
make test-allow

# Prompt-injected / over-limit ($100,000 > $50,000) -> 403 Forbidden from OPA
make test-deny
```

Note that `workload/main.go` deliberately sends a spoofed header (`X-Actor-Token: Bearer spoofed-by-prompt-injected-actor`). Agent Substrate's `atenet-egress` overwrites it out-of-band with `trader-01`'s cryptographically signed `actorJwt` before the request reaches `agentgateway`.

### 4. Prove Stale Snapshot Revocation

Verify that policy updates take effect immediately even for Actors resumed from older memory snapshots:

```bash
# 1. Suspend trader-01 to object storage
kubectl ate suspend actor trader-01 -a policy-demo

# 2. Tighten the Rego cap from $50,000 to $10,000 and commit to Git
sed -i 's/max_trade_usd := 50000/max_trade_usd := 10000/' policies/agent/authz.rego
sed -i 's/notional_usd": 25000/notional_usd": 5000/' policies/agent/authz_test.rego
git commit -am "policy: lower automated trade draft cap to 10000"

# 3. Publish the updated bundle via GitOps
make publish-policy

# 4. Wake trader-01 with the exact same $25,000 request that previously succeeded
make test-allow
```

**Expected result:** `trader-01` wakes from its older memory snapshot (preserving its original `boot_id` and incrementing `mem_calls`), yet the `$25,000` trade draft is immediately blocked with **`403 Forbidden`**.

### 5. Inspect OPA Decision Logs

```bash
make logs-opa
```

Each JSON decision log entry links:

* `"revision"` — the exact Git commit SHA of the active Rego bundle.
* `x-actor-token` — the `actorJwt` injected by `atenet-egress` for `actor/policy-demo/trader-01`.
* `"allowed": false` — the deterministic enforcement verdict and reason.

## Teardown

Remove all demo resources from your `kind` cluster:

```bash
make teardown
```
