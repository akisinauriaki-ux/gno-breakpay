package mcp_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/breakpay/breakpay-bot/internal/abci"
	"github.com/breakpay/breakpay-bot/internal/mcp"
)

func TestServer_FullMCPHandshakeAndTools(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/status":
			_, _ = w.Write([]byte(`{"result":{"node_info":{"network":"onyx-1","version":"v1.0.0-rc.0","moniker":"m"},"sync_info":{"latest_block_height":"1480100","latest_block_time":"2026-11-28T17:10:00Z","catching_up":false}}}`))
		case "/abci_query":
			b64 := base64.StdEncoding.EncodeToString([]byte("# BreakPay Arena Live"))
			_, _ = w.Write([]byte(`{"result":{"response":{"code":0,"data":"` + b64 + `"}}}`))
		}
	}))
	defer srv.Close()

	chainClient, err := abci.NewClient(srv.URL, srv.Client())
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}

	requests := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"breakpay_chain_status","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"breakpay_inspect_arena","arguments":{"realm_pkg_path":"gno.land/r/breakpay/arena"}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"breakpay_compute_commit","arguments":{"sub_id":1,"breaker":"g1alice","salt":"s","input":"0,1000,0"}}}`,
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"breakpay_hunt_amm_slop","arguments":{"profile":"slop_rounding","sub_id":2}}}`,
		`{"jsonrpc":"2.0","id":7,"method":"unknown/method"}`,
		`{not valid json`,
	}, "\n") + "\n"

	var out bytes.Buffer
	s := mcp.NewServer(chainClient)
	if err := s.Serve(context.Background(), strings.NewReader(requests), &out); err != nil {
		t.Fatalf("Serve error: %v", err)
	}

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 8 {
		t.Fatalf("expected 8 responses (notification skipped), got %d:\n%s", len(lines), out.String())
	}

	for i, l := range lines {
		var m map[string]any
		if err := json.Unmarshal([]byte(l), &m); err != nil {
			t.Fatalf("line %d invalid json: %v", i, err)
		}
		if m["jsonrpc"] != "2.0" {
			t.Fatalf("line %d missing jsonrpc 2.0: %v", i, m)
		}
	}

	if !strings.Contains(lines[0], "breakpay-bot") {
		t.Fatalf("initialize missing serverInfo: %s", lines[0])
	}
	if !strings.Contains(lines[1], "breakpay_hunt_amm_slop") {
		t.Fatalf("tools/list missing expected tool: %s", lines[1])
	}
	if !strings.Contains(lines[2], "onyx-1") {
		t.Fatalf("chain_status missing onyx-1: %s", lines[2])
	}
	if !strings.Contains(lines[3], "BreakPay Arena Live") {
		t.Fatalf("inspect_arena missing render output: %s", lines[3])
	}
	if !strings.Contains(lines[4], "commit_hash") {
		t.Fatalf("compute_commit missing commit_hash: %s", lines[4])
	}
	if !strings.Contains(lines[5], "1000,1000,100") || !strings.Contains(lines[5], "spec_violation") {
		t.Fatalf("hunt_amm_slop missing expected counter-example: %s", lines[5])
	}
	if !strings.Contains(lines[6], "-32601") {
		t.Fatalf("expected method-not-found -32601, got %s", lines[6])
	}
	if !strings.Contains(lines[7], "-32700") {
		t.Fatalf("expected parse error -32700, got %s", lines[7])
	}
}

func TestServer_ToolErrorCases(t *testing.T) {
	t.Parallel()

	requests := strings.Join([]string{
		"",
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"breakpay_chain_status","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"breakpay_inspect_arena","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"breakpay_hunt_amm_slop","arguments":{"profile":""}}}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"breakpay_hunt_amm_slop","arguments":{"profile":"bad"}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"breakpay_compute_commit","arguments":{"sub_id":1,"breaker":"","salt":"s","input":"x"}}}`,
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"no_such_tool","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":"not_an_object"}`,
	}, "\n") + "\n"

	var out bytes.Buffer
	s := mcp.NewServer(nil)
	if err := s.Serve(context.Background(), strings.NewReader(requests), &out); err != nil {
		t.Fatalf("Serve: %v", err)
	}
	body := out.String()
	if strings.Count(body, `"isError":true`) != 7 {
		t.Fatalf("expected 7 tool error responses, got:\n%s", body)
	}

	// Verify cancelled context halts Serve immediately.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := s.Serve(ctx, strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"tools/list"}`+"\n"), &out); err == nil {
		t.Fatal("expected context canceled error from Serve")
	}

	// Verify write failure and read failure propagate cleanly from Serve.
	if err := s.Serve(context.Background(), strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"tools/list"}`+"\n"), failWriter{}); err == nil {
		t.Fatal("expected write error from Serve")
	}
	if err := s.Serve(context.Background(), failReader{}, &out); err == nil {
		t.Fatal("expected read error from Serve")
	}
}

type failWriter struct{}

func (failWriter) Write([]byte) (int, error) { return 0, errors.New("write broken") }

type failReader struct{}

func (failReader) Read([]byte) (int, error) { return 0, errors.New("read broken") }
