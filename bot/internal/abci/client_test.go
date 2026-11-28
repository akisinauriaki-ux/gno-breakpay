package abci_test

import (
	"context"
	"encoding/base64"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/breakpay/breakpay-bot/internal/abci"
)

func TestNewClientValidation(t *testing.T) {
	t.Parallel()

	if _, err := abci.NewClient("ftp://evil.example", nil); !errors.Is(err, abci.ErrInvalidURL) {
		t.Fatalf("expected ErrInvalidURL for ftp scheme, got %v", err)
	}
	if _, err := abci.NewClient("not-a-url", nil); !errors.Is(err, abci.ErrInvalidURL) {
		t.Fatalf("expected ErrInvalidURL for schemeless host, got %v", err)
	}
	c, err := abci.NewClient("", nil)
	if err != nil || c == nil {
		t.Fatalf("empty url should default cleanly, got err=%v", err)
	}
}

func TestClient_StatusAndABCIQueries(t *testing.T) {
	t.Parallel()

	renderedMD := "# BreakPay — Live on Onyx\n- Guard #1: ACTIVE"
	evalOut := `(true bool, "ok" string)`

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/status":
			_, _ = w.Write([]byte(`{"result":{"node_info":{"network":"onyx-1","version":"v1.0.0-rc.0","moniker":"test-node"},"sync_info":{"latest_block_height":"1480000","latest_block_time":"2026-11-28T17:00:00Z","catching_up":false}}}`))
		case "/abci_query":
			qPath := r.URL.Query().Get("path")
			switch qPath {
			case `"vm/qrender"`:
				b64 := base64.StdEncoding.EncodeToString([]byte(renderedMD))
				_, _ = w.Write([]byte(`{"result":{"response":{"ResponseBase":{"Error":null,"Data":"` + b64 + `","Log":""}}}}`))
			case `"vm/qeval"`:
				b64 := base64.StdEncoding.EncodeToString([]byte(evalOut))
				_, _ = w.Write([]byte(`{"result":{"response":{"code":0,"value":"` + b64 + `"}}}`))
			default:
				http.Error(w, "unknown path", http.StatusBadRequest)
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	client, err := abci.NewClient(srv.URL, srv.Client())
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}

	ctx := context.Background()
	st, err := client.Status(ctx)
	if err != nil {
		t.Fatalf("Status: %v", err)
	}
	if st.Network != "onyx-1" || st.LatestBlockHeight != 1480000 || st.CatchingUp {
		t.Fatalf("unexpected status: %+v", st)
	}

	md, err := client.QueryRender(ctx, "gno.land/r/breakpay/arena", "")
	if err != nil || md != renderedMD {
		t.Fatalf("QueryRender got (%q, %v), want %q", md, err, renderedMD)
	}

	ev, err := client.QueryEval(ctx, "gno.land/r/breakpay/arena", "CheckArenaSolvency()")
	if err != nil || ev != evalOut {
		t.Fatalf("QueryEval got (%q, %v), want %q", ev, err, evalOut)
	}
}

func TestClient_ErrorModesAndOversizedBody(t *testing.T) {
	t.Parallel()

	t.Run("http_500", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			http.Error(w, "boom", http.StatusInternalServerError)
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.Status(context.Background()); !errors.Is(err, abci.ErrRPCStatus) {
			t.Fatalf("expected ErrRPCStatus, got %v", err)
		}
	})

	t.Run("abci_nonzero_code", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.Contains(r.URL.RawQuery, "vm%2Fqeval") {
				_, _ = w.Write([]byte(`{"result":{"response":{"ResponseBase":{"Error":{"@type":"/tm.ABCIError"},"Log":"tm2 error"}}}}`))
				return
			}
			_, _ = w.Write([]byte(`{"result":{"response":{"code":1,"log":"package not found"}}}`))
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.QueryRender(context.Background(), "gno.land/r/missing", ""); !errors.Is(err, abci.ErrRPCStatus) {
			t.Fatalf("expected ErrRPCStatus, got %v", err)
		}
		if _, err := c.QueryEval(context.Background(), "gno.land/r/missing", "Foo()"); !errors.Is(err, abci.ErrRPCStatus) {
			t.Fatalf("expected ErrRPCStatus for tm2 ResponseBase.Error, got %v", err)
		}
	})

	t.Run("oversized_body", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(strings.Repeat("A", int(abci.MaxResponseBytes)+16)))
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.Status(context.Background()); !errors.Is(err, abci.ErrResponseTooLarge) {
			t.Fatalf("expected ErrResponseTooLarge, got %v", err)
		}
	})

	t.Run("rpc_error_envelope_and_empty_abci_data", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			switch r.URL.Path {
			case "/status":
				_, _ = w.Write([]byte(`{"error":{"code":-32603,"message":"internal node error"}}`))
			case "/abci_query":
				if strings.Contains(r.URL.RawQuery, "vm%2Fqeval") {
					_, _ = w.Write([]byte(`{"result":{"response":{"code":0,"data":"","value":""}}}`))
					return
				}
				_, _ = w.Write([]byte(`{"error":{"code":-32000,"message":"abci rpc error"}}`))
			}
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.Status(context.Background()); !errors.Is(err, abci.ErrRPCStatus) {
			t.Fatalf("expected ErrRPCStatus from status error envelope, got %v", err)
		}
		if _, err := c.QueryRender(context.Background(), "gno.land/r/a/b", ""); !errors.Is(err, abci.ErrRPCStatus) {
			t.Fatalf("expected ErrRPCStatus from abci error envelope, got %v", err)
		}
		emptyOut, err := c.QueryEval(context.Background(), "gno.land/r/a/b", "Noop()")
		if err != nil || emptyOut != "" {
			t.Fatalf("expected empty output with nil err, got (%q, %v)", emptyOut, err)
		}
	})

	t.Run("bad_json_bad_height_bad_base64", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			switch r.URL.Path {
			case "/status":
				_, _ = w.Write([]byte(`{"result":{"sync_info":{"latest_block_height":"not_a_number"}}}`))
			case "/abci_query":
				_, _ = w.Write([]byte(`{"result":{"response":{"code":0,"data":"!!!not_base64!!!"}}}`))
			}
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.Status(context.Background()); err == nil {
			t.Fatal("expected height parse error")
		}
		if _, err := c.QueryRender(context.Background(), "gno.land/r/a/b", ""); err == nil {
			t.Fatal("expected base64 decode error")
		}
	})

	t.Run("query_validation_and_timeout", func(t *testing.T) {
		t.Parallel()
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			time.Sleep(150 * time.Millisecond)
			_, _ = w.Write([]byte(`{}`))
		}))
		defer srv.Close()

		c, _ := abci.NewClient(srv.URL, srv.Client())
		if _, err := c.QueryRender(context.Background(), "", ""); !errors.Is(err, abci.ErrInvalidQuery) {
			t.Fatalf("expected ErrInvalidQuery, got %v", err)
		}
		if _, err := c.QueryEval(context.Background(), "gno.land/r/x", ""); !errors.Is(err, abci.ErrInvalidQuery) {
			t.Fatalf("expected ErrInvalidQuery, got %v", err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
		defer cancel()
		if _, err := c.Status(ctx); err == nil {
			t.Fatal("expected context deadline error")
		}
	})
}
