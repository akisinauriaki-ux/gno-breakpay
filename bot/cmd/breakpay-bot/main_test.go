package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCLI_AllSubcommands(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/status":
			_, _ = w.Write([]byte(`{"result":{"node_info":{"network":"onyx-1","version":"v1.0.0-rc.0","moniker":"n"},"sync_info":{"latest_block_height":"1480200","latest_block_time":"2026-11-28T17:15:00Z","catching_up":false}}}`))
		case "/abci_query":
			b64 := base64.StdEncoding.EncodeToString([]byte("# BreakPay Render OK"))
			_, _ = w.Write([]byte(`{"result":{"response":{"code":0,"data":"` + b64 + `"}}}`))
		}
	}))
	defer srv.Close()

	ctx := context.Background()

	// 1. status
	var out, errBuf bytes.Buffer
	if code := run(ctx, []string{"status", "-rpc", srv.URL}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("status failed code=%d err=%s", code, errBuf.String())
	}
	if !strings.Contains(out.String(), `"network": "onyx-1"`) {
		t.Fatalf("unexpected status output: %s", out.String())
	}

	// 2. inspect
	out.Reset()
	errBuf.Reset()
	if code := run(ctx, []string{"inspect", "-rpc", srv.URL, "-realm", "gno.land/r/breakpay/arena"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("inspect failed code=%d err=%s", code, errBuf.String())
	}
	if !strings.Contains(out.String(), "BreakPay Render OK") {
		t.Fatalf("unexpected inspect output: %s", out.String())
	}

	// 3. commit
	out.Reset()
	errBuf.Reset()
	if code := run(ctx, []string{"commit", "-sub", "1", "-breaker", "g1alice", "-salt", "s", "-input", "0,1000,0"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("commit failed code=%d err=%s", code, errBuf.String())
	}
	if !strings.Contains(out.String(), `"commit_hash"`) {
		t.Fatalf("unexpected commit output: %s", out.String())
	}

	// 4. hunt
	out.Reset()
	errBuf.Reset()
	if code := run(ctx, []string{"hunt", "-profile", "slop_panic", "-sub", "2"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("hunt failed code=%d err=%s", code, errBuf.String())
	}
	if !strings.Contains(out.String(), `"found": true`) || !strings.Contains(out.String(), `"0,1000,0"`) {
		t.Fatalf("unexpected hunt output: %s", out.String())
	}

	// 5. mcp
	out.Reset()
	errBuf.Reset()
	mcpReq := `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"breakpay_chain_status","arguments":{}}}` + "\n"
	if code := run(ctx, []string{"mcp", "-rpc", srv.URL}, strings.NewReader(mcpReq), &out, &errBuf); code != 0 {
		t.Fatalf("mcp failed code=%d err=%s", code, errBuf.String())
	}
	if !strings.Contains(out.String(), "onyx-1") {
		t.Fatalf("unexpected mcp output: %s", out.String())
	}

	// 6. help & error exits
	out.Reset()
	if code := run(ctx, []string{"help"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("help should exit 0, got %d", code)
	}
	if code := run(ctx, nil, strings.NewReader(""), &out, &errBuf); code != 2 {
		t.Fatalf("empty args should exit 2, got %d", code)
	}
	if code := run(ctx, []string{"badcmd"}, strings.NewReader(""), &out, &errBuf); code != 2 {
		t.Fatalf("unknown cmd should exit 2, got %d", code)
	}
	if code := run(ctx, []string{"commit", "-sub", "0"}, strings.NewReader(""), &out, &errBuf); code != 1 {
		t.Fatalf("invalid commit should exit 1, got %d", code)
	}
	if code := run(ctx, []string{"status", "-bogus"}, strings.NewReader(""), &out, &errBuf); code != 1 {
		t.Fatalf("invalid status flag should exit 1, got %d", code)
	}
	if code := run(ctx, []string{"status", "-rpc", "ftp://bad"}, strings.NewReader(""), &out, &errBuf); code != 1 {
		t.Fatalf("invalid status rpc url should exit 1, got %d", code)
	}
}
