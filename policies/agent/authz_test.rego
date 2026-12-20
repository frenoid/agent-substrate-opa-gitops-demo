package agent.authz_test

import rego.v1

import data.agent.authz

# Helper: builds an unsigned test JWT matching Agent Substrate's actorJwt claim schema.
mock_jwt(sub, atespace) := sprintf("eyJhbGciOiJFUzI1NiJ9.%s.sig", [base64url.encode_no_pad(json.marshal({
	"sub": sub,
	"aud": ["https://agentgateway.policy-demo.svc.cluster.local"],
	"actor.ate.dev": {
		"atespace": atespace,
		"actorName": "trader-01",
		"actorUID": "uid-test-123",
	},
}))])

make_input(token, payload) := {
	"attributes": {
		"request": {
			"http": {
				"method": "POST",
				"path": "/mcp",
				"headers": {
					"content-type": "application/json",
					"x-actor-token": sprintf("Bearer %s", [token]),
				},
				"body": json.marshal(payload),
			},
		},
	},
}

test_allow_read_only_quote if {
	tok := mock_jwt("actor/policy-demo/trader-01", "policy-demo")
	inp := make_input(tok, {
		"jsonrpc": "2.0",
		"id": 1,
		"method": "tools/call",
		"params": {"name": "get_market_quote", "arguments": {"symbol": "AAPL"}},
	})
	authz.allow with input as inp
}

test_allow_trade_within_cap if {
	tok := mock_jwt("actor/policy-demo/trader-01", "policy-demo")
	inp := make_input(tok, {
		"jsonrpc": "2.0",
		"id": 2,
		"method": "tools/call",
		"params": {"name": "create_trade_draft", "arguments": {"symbol": "AAPL", "notional_usd": 25000}},
	})
	authz.allow with input as inp
}

test_deny_prompt_injected_over_cap_trade if {
	tok := mock_jwt("actor/policy-demo/trader-01", "policy-demo")
	inp := make_input(tok, {
		"jsonrpc": "2.0",
		"id": 3,
		"method": "tools/call",
		"params": {"name": "create_trade_draft", "arguments": {"symbol": "AAPL", "notional_usd": 100000}},
	})
	not authz.allow with input as inp
	resp := authz.decision with input as inp
	resp.http_status == 403
}

test_deny_worker_for_actor_token if {
	tok := mock_jwt("worker-for-actor/policy-demo/trader-01", "policy-demo")
	inp := make_input(tok, {
		"jsonrpc": "2.0",
		"id": 4,
		"method": "tools/call",
		"params": {"name": "get_market_quote", "arguments": {"symbol": "AAPL"}},
	})
	not authz.allow with input as inp
}

test_deny_wrong_atespace if {
	tok := mock_jwt("actor/other-bu/trader-01", "other-bu")
	inp := make_input(tok, {
		"jsonrpc": "2.0",
		"id": 5,
		"method": "tools/call",
		"params": {"name": "get_market_quote", "arguments": {"symbol": "AAPL"}},
	})
	not authz.allow with input as inp
}
