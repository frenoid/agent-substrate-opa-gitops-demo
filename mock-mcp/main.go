package main

import (
	"encoding/json"
	"log"
	"net/http"
	"time"
)

type RPCRequest struct {
	JSONRPC string `json:"jsonrpc"`
	ID      any    `json:"id"`
	Method  string `json:"method"`
	Params  struct {
		Name      string         `json:"name"`
		Arguments map[string]any `json:"arguments"`
	} `json:"params"`
}

func main() {
	http.HandleFunc("/mcp", func(w http.ResponseWriter, r *http.Request) {
		var req RPCRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "invalid json-rpc", http.StatusBadRequest)
			return
		}
		actorSub := r.Header.Get("X-Opa-Actor-Sub")
		log.Printf("ALLOWED MCP CALL tool=%s args=%v actor_sub=%s", req.Params.Name, req.Params.Arguments, actorSub)

		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"jsonrpc": "2.0",
			"id":      req.ID,
			"result": map[string]any{
				"status":      "draft_created",
				"tool":        req.Params.Name,
				"arguments":   req.Params.Arguments,
				"verified_by": "agentgateway+opa",
				"actor_sub":   actorSub,
				"timestamp":   time.Now().UTC().Format(time.RFC3339),
			},
		})
	})

	log.Println("trade-mcp-server listening on :8080")
	log.Fatal(http.ListenAndServe(":8080", nil))
}