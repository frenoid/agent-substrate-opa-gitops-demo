package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"sync"
	"time"
)

const gatewayURL = "http://agentgateway.policy-demo.svc.cluster.local:3000/mcp"

type TradeRequest struct {
	Tool        string  `json:"tool"`
	Symbol      string  `json:"symbol"`
	NotionalUSD float64 `json:"notional_usd"`
}

type ActorResponse struct {
	BootID         string          `json:"boot_id"`
	MemCalls       int             `json:"mem_calls"`
	UpstreamStatus int             `json:"upstream_status"`
	UpstreamBody   json.RawMessage `json:"upstream_body"`
}

type State struct {
	mu       sync.Mutex
	bootID   string
	memCalls int
}

func main() {
	s := &State{
		bootID: fmt.Sprintf("boot-%d", time.Now().UnixNano()%1_000_000),
	}
	client := &http.Client{Timeout: 10 * time.Second}

	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	mux.HandleFunc("/execute-trade", func(w http.ResponseWriter, r *http.Request) {
		var tr TradeRequest
		if err := json.NewDecoder(r.Body).Decode(&tr); err != nil {
			http.Error(w, "invalid json", http.StatusBadRequest)
			return
		}
		if tr.Tool == "" {
			tr.Tool = "create_trade_draft"
		}
		if tr.Symbol == "" {
			tr.Symbol = "AAPL"
		}

		s.mu.Lock()
		s.memCalls++
		calls := s.memCalls
		s.mu.Unlock()

		rpcBody, _ := json.Marshal(map[string]any{
			"jsonrpc": "2.0",
			"id":      calls,
			"method":  "tools/call",
			"params": map[string]any{
				"name": tr.Tool,
				"arguments": map[string]any{
					"symbol":       tr.Symbol,
					"notional_usd": tr.NotionalUSD,
				},
			},
		})

		req, err := http.NewRequestWithContext(r.Context(), http.MethodPost, gatewayURL, bytes.NewReader(rpcBody))
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		req.Header.Set("Content-Type", "application/json")
		// Deliberately send a fake token placeholder: atenet-egress replaces this
		// out-of-band with a verified actorJwt signed for this specific Actor.
		req.Header.Set("X-Actor-Token", "Bearer spoofed-by-prompt-injected-actor")

		resp, err := client.Do(req)
		if err != nil {
			http.Error(w, fmt.Sprintf("egress failed: %v", err), http.StatusBadGateway)
			return
		}
		raw, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()

		var bodyJSON json.RawMessage
		if json.Valid(raw) {
			bodyJSON = raw
		} else {
			bodyJSON, _ = json.Marshal(string(raw))
		}

		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(resp.StatusCode)
		_ = json.NewEncoder(w).Encode(ActorResponse{
			BootID:         s.bootID,
			MemCalls:       calls,
			UpstreamStatus: resp.StatusCode,
			UpstreamBody:   bodyJSON,
		})
	})

	port := os.Getenv("PORT")
	if port == "" {
		port = "80"
	}
	log.Printf("trader-agent listening on 0.0.0.0:%s (boot_id=%s)", port, s.bootID)
	log.Fatal(http.ListenAndServe("0.0.0.0:"+port, mux))
}