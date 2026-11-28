// Package abci implements a minimal, production-hardened HTTP/1.1+TLS1.2
// Tendermint2/Gno.land ABCI RPC client for querying live chain status,
// vm/qrender pages, and vm/qeval expressions on Onyx testnet or mainnet.
package abci

import (
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	// DefaultRPCURL points at Gno.land's live Onyx testnet RPC.
	DefaultRPCURL = "https://rpc.onyx.testnets.gno.land"
	// DefaultTimeout bounds every HTTP RPC call when no tighter context deadline exists.
	DefaultTimeout = 10 * time.Second
	// MaxResponseBytes caps any single RPC HTTP response body at 1 MiB.
	MaxResponseBytes int64 = 1 << 20
	// bodyDrainLimit drains remaining HTTP/1.1 response bytes so connections stay pooled.
	bodyDrainLimit int64 = 256 << 10
)

// Sentinel errors returned by Client methods.
var (
	ErrInvalidURL       = errors.New("invalid rpc url")
	ErrRPCStatus        = errors.New("rpc returned error status")
	ErrResponseTooLarge = errors.New("rpc response exceeds 1 MiB limit")
	ErrInvalidQuery     = errors.New("invalid abci query parameters")
)

// ChainStatus summarizes live node info from Tendermint2 `/status`.
type ChainStatus struct {
	Network           string `json:"network"`
	Version           string `json:"version"`
	Moniker           string `json:"moniker"`
	LatestBlockHeight int64  `json:"latest_block_height"`
	LatestBlockTime   string `json:"latest_block_time"`
	CatchingUp        bool   `json:"catching_up"`
}

// Client queries a Gno.land Tendermint2 RPC endpoint safely with bounded reads
// and connection pooling.
type Client struct {
	baseURL    string
	httpClient *http.Client
}

// NewClient constructs a hardened ABCI RPC client validating the endpoint scheme.
func NewClient(rpcURL string, httpClient *http.Client) (*Client, error) {
	trimmed := strings.TrimRight(strings.TrimSpace(rpcURL), "/")
	if trimmed == "" {
		trimmed = DefaultRPCURL
	}
	parsed, err := url.Parse(trimmed)
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, fmt.Errorf("%w: %q", ErrInvalidURL, rpcURL)
	}
	if httpClient == nil {
		transport := &http.Transport{
			TLSClientConfig: &tls.Config{
				MinVersion: tls.VersionTLS12,
			},
			MaxIdleConns:        16,
			IdleConnTimeout:     60 * time.Second,
			TLSHandshakeTimeout: 5 * time.Second,
		}
		httpClient = &http.Client{
			Timeout:   DefaultTimeout,
			Transport: transport,
		}
	}
	return &Client{
		baseURL:    trimmed,
		httpClient: httpClient,
	}, nil
}

type statusEnvelope struct {
	Result struct {
		NodeInfo struct {
			Network string `json:"network"`
			Version string `json:"version"`
			Moniker string `json:"moniker"`
		} `json:"node_info"`
		SyncInfo struct {
			LatestBlockHeight string `json:"latest_block_height"`
			LatestBlockTime   string `json:"latest_block_time"`
			CatchingUp        bool   `json:"catching_up"`
		} `json:"sync_info"`
	} `json:"result"`
	Error *rpcErrorObj `json:"error,omitempty"`
}

type abciQueryEnvelope struct {
	Result struct {
		Response struct {
			ResponseBase *struct {
				Error any    `json:"Error"`
				Data  string `json:"Data"`
				Log   string `json:"Log"`
			} `json:"ResponseBase,omitempty"`
			Code  int    `json:"code"`
			Log   string `json:"log"`
			Data  string `json:"data"`
			Value string `json:"value"`
		} `json:"response"`
	} `json:"result"`
	Error *rpcErrorObj `json:"error,omitempty"`
}

type rpcErrorObj struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	Data    string `json:"data"`
}

// Status queries `/status` and returns structured live chain metadata.
func (c *Client) Status(ctx context.Context) (ChainStatus, error) {
	if ctx == nil {
		return ChainStatus{}, fmt.Errorf("%w: nil context", ErrInvalidQuery)
	}
	body, err := c.getBounded(ctx, c.baseURL+"/status")
	if err != nil {
		return ChainStatus{}, err
	}
	var env statusEnvelope
	if err := json.Unmarshal(body, &env); err != nil {
		return ChainStatus{}, fmt.Errorf("decode status json: %w", err)
	}
	if env.Error != nil {
		return ChainStatus{}, fmt.Errorf("%w: rpc %d: %s", ErrRPCStatus, env.Error.Code, env.Error.Message)
	}
	height, err := strconv.ParseInt(env.Result.SyncInfo.LatestBlockHeight, 10, 64)
	if err != nil {
		return ChainStatus{}, fmt.Errorf("parse block height %q: %w", env.Result.SyncInfo.LatestBlockHeight, err)
	}
	return ChainStatus{
		Network:           env.Result.NodeInfo.Network,
		Version:           env.Result.NodeInfo.Version,
		Moniker:           env.Result.NodeInfo.Moniker,
		LatestBlockHeight: height,
		LatestBlockTime:   env.Result.SyncInfo.LatestBlockTime,
		CatchingUp:        env.Result.SyncInfo.CatchingUp,
	}, nil
}

// QueryRender invokes Gno's stateless ABCI `vm/qrender` query to fetch live
// rendered Markdown directly from a deployed realm.
func (c *Client) QueryRender(ctx context.Context, realmPkgPath, renderPath string) (string, error) {
	if ctx == nil || strings.TrimSpace(realmPkgPath) == "" {
		return "", fmt.Errorf("%w: realmPkgPath required", ErrInvalidQuery)
	}
	payload := realmPkgPath + ":" + renderPath
	return c.abciQuery(ctx, "vm/qrender", payload)
}

// QueryEval invokes Gno's stateless ABCI `vm/qeval` query to evaluate a
// read-only Gno expression against a deployed realm or pure /p/ package.
func (c *Client) QueryEval(ctx context.Context, pkgPath, expr string) (string, error) {
	if ctx == nil || strings.TrimSpace(pkgPath) == "" || strings.TrimSpace(expr) == "" {
		return "", fmt.Errorf("%w: pkgPath and expr required", ErrInvalidQuery)
	}
	payload := pkgPath + "." + expr
	return c.abciQuery(ctx, "vm/qeval", payload)
}

func (c *Client) abciQuery(ctx context.Context, abciPath, dataStr string) (string, error) {
	hexData := "0x" + hex.EncodeToString([]byte(dataStr))
	params := url.Values{}
	params.Set("path", `"`+abciPath+`"`)
	params.Set("data", hexData)
	reqURL := c.baseURL + "/abci_query?" + params.Encode()

	body, err := c.getBounded(ctx, reqURL)
	if err != nil {
		return "", err
	}
	var env abciQueryEnvelope
	if err := json.Unmarshal(body, &env); err != nil {
		return "", fmt.Errorf("decode abci_query json: %w", err)
	}
	if env.Error != nil {
		return "", fmt.Errorf("%w: rpc %d: %s", ErrRPCStatus, env.Error.Code, env.Error.Message)
	}
	resp := env.Result.Response
	if resp.ResponseBase != nil && resp.ResponseBase.Error != nil {
		return "", fmt.Errorf("%w: tm2 abci error: %v (%s)", ErrRPCStatus, resp.ResponseBase.Error, resp.ResponseBase.Log)
	}
	if resp.Code != 0 {
		return "", fmt.Errorf("%w: abci code %d: %s", ErrRPCStatus, resp.Code, resp.Log)
	}
	encoded := ""
	if resp.ResponseBase != nil && resp.ResponseBase.Data != "" {
		encoded = resp.ResponseBase.Data
	} else if resp.Data != "" {
		encoded = resp.Data
	} else {
		encoded = resp.Value
	}
	if encoded == "" {
		return "", nil
	}
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return "", fmt.Errorf("decode abci base64 data: %w", err)
	}
	return string(decoded), nil
}

func (c *Client) getBounded(ctx context.Context, reqURL string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err != nil {
		return nil, fmt.Errorf("build request: %w", err)
	}
	req.Header.Set("Accept", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("http get: %w", err)
	}
	defer func() {
		_, _ = io.CopyN(io.Discard, resp.Body, bodyDrainLimit)
		_ = resp.Body.Close()
	}()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%w: http %d", ErrRPCStatus, resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, MaxResponseBytes+1))
	if err != nil {
		return nil, fmt.Errorf("read response: %w", err)
	}
	if int64(len(data)) > MaxResponseBytes {
		return nil, ErrResponseTooLarge
	}
	return data, nil
}
