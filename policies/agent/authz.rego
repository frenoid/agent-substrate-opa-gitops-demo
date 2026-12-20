package agent.authz

import rego.v1

# Edit this single constant, commit to Git, and run `make publish-policy`
# to demonstrate live GitOps enforcement and Stale Snapshot Revocation.
max_trade_usd := 50000

expected_atespace := "policy-demo"
expected_audience := "https://agentgateway.policy-demo.svc.cluster.local"

default allow := false

# Parse incoming MCP JSON-RPC payload buffered by agentgateway ext_authz.
mcp_body := parsed if {
	raw := object.get(input.attributes.request.http, "body", "")
	raw != ""
	parsed := json.unmarshal(raw)
} else := input.parsed_body if {
	input.parsed_body
} else := {}

# Extract the actorJwt injected by Agent Substrate's atenet-egress.
# NOTE: In production, verify the signature against ate-idp-server's JWKS
# (/openid/v1/jwks) using io.jwt.decode_verify or agentgateway jwtAuth.
raw_actor_token := trim_prefix(header, "Bearer ") if {
	header := input.attributes.request.http.headers["x-actor-token"]
	startswith(header, "Bearer ")
}

actor_claims := payload if {
	[_, payload, _] := io.jwt.decode(raw_actor_token)
}

# Verify Agent Substrate actorJwt structure (rejects worker-for-actor tokens).
verified_actor if {
	startswith(actor_claims.sub, "actor/")
	actor_claims["actor.ate.dev"].atespace == expected_atespace
	expected_audience in actor_claims.aud
}

tool_name := mcp_body.params.name if {
	mcp_body.method == "tools/call"
}

notional_usd := to_number(mcp_body.params.arguments.notional_usd) if {
	mcp_body.method == "tools/call"
}

# Rule 1: Allow read-only market quote lookups for any verified actor in policy-demo.
allow if {
	verified_actor
	tool_name == "get_market_quote"
}

# Rule 2: Allow trade drafts strictly within the deterministic USD cap.
allow if {
	verified_actor
	tool_name == "create_trade_draft"
	notional_usd > 0
	notional_usd <= max_trade_usd
}

deny_reason := "unverified or missing Agent Substrate actorJwt" if {
	not verified_actor
} else := sprintf("notional_usd (%v) exceeds policy cap of %v USD", [notional_usd, max_trade_usd]) if {
	tool_name == "create_trade_draft"
	notional_usd > max_trade_usd
} else := sprintf("tool %q is not permitted by policy", [tool_name]) if {
	tool_name
} else := "request denied by default-deny OPA policy"

# Structured response consumed by opa-envoy-plugin (plugins.envoy_ext_authz_grpc.path=agent/authz/decision).
decision := {
	"allowed": true,
	"headers": {
		"x-opa-actor-sub": actor_claims.sub,
		"x-opa-decision": "allow",
	},
} if {
	allow
} else := {
	"allowed": false,
	"http_status": 403,
	"headers": {
		"content-type": "application/json",
		"x-opa-decision": "deny",
	},
	"body": json.marshal({
		"error": "policy_denied",
		"reason": deny_reason,
		"policy_cap_usd": max_trade_usd,
	}),
}
