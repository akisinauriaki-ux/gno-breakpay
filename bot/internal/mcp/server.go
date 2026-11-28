// Package mcp implements a pure-stdlib JSON-RPC 2.0 stdio Model Context
// Protocol (MCP) server for BreakPay so AI coding agents (Claude Code, Cursor,
// Gemini CLI) can inspect live Onyx BreakPay guards/bounties, hunt AMM slop,
// and compute anti-front-running commit hashes directly alongside gnomcp.
package mcp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"

	"github.com/breakpay/breakpay-bot/internal/abci"
	"github.com/breakpay/breakpay-bot/internal/domain"
	"github.com/breakpay/breakpay-bot/internal/hunter"
)

const (
	protocolVersion = "2024-11-05"
	maxLineBytes    = 1 << 20 // 1 MiB scanner ceiling
)

// ChainReader is the narrow hexagonal port required by the MCP server.
type ChainReader interface {
	Status(ctx context.Context) (abci.ChainStatus, error)
	QueryRender(ctx context.Context, realmPkgPath, renderPath string) (string, error)
}

// Server processes newline-delimited JSON-RPC 2.0 MCP requests.
type Server struct {
	chain ChainReader
}

// NewServer constructs an MCP server wired to a ChainReader implementation.
func NewServer(chain ChainReader) *Server {
	return &Server{chain: chain}
}

type rpcRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
}

type rpcResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Result  any             `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type toolSpec struct {
	Name        string         `json:"name"`
	Description string         `json:"description"`
	InputSchema map[string]any `json:"inputSchema"`
}

type toolCallParams struct {
	Name      string          `json:"name"`
	Arguments json.RawMessage `json:"arguments"`
}

type toolTextContent struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

type toolCallResult struct {
	Content []toolTextContent `json:"content"`
	IsError bool              `json:"isError,omitempty"`
}

// Serve reads newline-delimited JSON-RPC 2.0 messages from in and writes
// responses to out until EOF or context cancellation.
func (s *Server) Serve(ctx context.Context, in io.Reader, out io.Writer) error {
	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 4096), maxLineBytes)
	enc := json.NewEncoder(out)

	for scanner.Scan() {
		if err := ctx.Err(); err != nil {
			return err
		}
		line := scanner.Bytes()
		if len(line) == 0 {
			continue
		}
		resp, shouldRespond := s.handleLine(ctx, line)
		if !shouldRespond {
			continue
		}
		if err := enc.Encode(resp); err != nil {
			return fmt.Errorf("write mcp response: %w", err)
		}
	}
	if err := scanner.Err(); err != nil {
		return fmt.Errorf("read mcp stream: %w", err)
	}
	return nil
}

func (s *Server) handleLine(ctx context.Context, line []byte) (rpcResponse, bool) {
	var req rpcRequest
	if err := json.Unmarshal(line, &req); err != nil {
		return rpcResponse{
			JSONRPC: "2.0",
			Error:   &rpcError{Code: -32700, Message: "parse error"},
		}, true
	}
	// JSON-RPC notifications have no id and expect no response.
	if len(req.ID) == 0 && req.Method == "notifications/initialized" {
		return rpcResponse{}, false
	}

	switch req.Method {
	case "initialize":
		return okResp(req.ID, map[string]any{
			"protocolVersion": protocolVersion,
			"capabilities":    map[string]any{"tools": map[string]any{}},
			"serverInfo":      map[string]any{"name": "breakpay-bot", "version": "1.0.0"},
		}), true
	case "tools/list":
		return okResp(req.ID, map[string]any{"tools": registeredTools()}), true
	case "tools/call":
		res := s.dispatchTool(ctx, req.Params)
		return okResp(req.ID, res), true
	default:
		return rpcResponse{
			JSONRPC: "2.0",
			ID:      req.ID,
			Error:   &rpcError{Code: -32601, Message: "method not found: " + req.Method},
		}, true
	}
}

func (s *Server) dispatchTool(ctx context.Context, rawParams json.RawMessage) toolCallResult {
	var params toolCallParams
	if err := json.Unmarshal(rawParams, &params); err != nil {
		return errToolResult("invalid tool params: " + err.Error())
	}
	switch params.Name {
	case "breakpay_chain_status":
		return s.toolChainStatus(ctx)
	case "breakpay_inspect_arena":
		return s.toolInspectArena(ctx, params.Arguments)
	case "breakpay_compute_commit":
		return s.toolComputeCommit(params.Arguments)
	case "breakpay_hunt_amm_slop":
		return s.toolHuntAMM(params.Arguments)
	default:
		return errToolResult("unknown tool: " + params.Name)
	}
}

func (s *Server) toolChainStatus(ctx context.Context) toolCallResult {
	if s.chain == nil {
		return errToolResult("chain client not configured")
	}
	st, err := s.chain.Status(ctx)
	if err != nil {
		return errToolResult(err.Error())
	}
	return jsonToolResult(st)
}

func (s *Server) toolInspectArena(ctx context.Context, rawArgs json.RawMessage) toolCallResult {
	if s.chain == nil {
		return errToolResult("chain client not configured")
	}
	var args struct {
		RealmPkgPath string `json:"realm_pkg_path"`
		RenderPath   string `json:"render_path"`
	}
	if err := json.Unmarshal(rawArgs, &args); err != nil {
		return errToolResult("invalid arguments: " + err.Error())
	}
	if args.RealmPkgPath == "" {
		args.RealmPkgPath = "gno.land/r/breakpay/arena"
	}
	md, err := s.chain.QueryRender(ctx, args.RealmPkgPath, args.RenderPath)
	if err != nil {
		return errToolResult(err.Error())
	}
	return toolCallResult{Content: []toolTextContent{{Type: "text", Text: md}}}
}

func (s *Server) toolComputeCommit(rawArgs json.RawMessage) toolCallResult {
	var args struct {
		SubID   uint64 `json:"sub_id"`
		Breaker string `json:"breaker"`
		Salt    string `json:"salt"`
		Input   string `json:"input"`
	}
	if err := json.Unmarshal(rawArgs, &args); err != nil {
		return errToolResult("invalid arguments: " + err.Error())
	}
	hash, err := domain.ComputeCommitHash(args.SubID, args.Breaker, args.Salt, args.Input)
	if err != nil {
		return errToolResult(err.Error())
	}
	return jsonToolResult(map[string]any{
		"sub_id":      args.SubID,
		"breaker":     args.Breaker,
		"commit_hash": hash,
	})
}

func (s *Server) toolHuntAMM(rawArgs json.RawMessage) toolCallResult {
	var args struct {
		Profile      string `json:"profile"`
		ArenaPkgPath string `json:"arena_pkg_path"`
		SubID        uint64 `json:"sub_id"`
	}
	if err := json.Unmarshal(rawArgs, &args); err != nil {
		return errToolResult("invalid arguments: " + err.Error())
	}
	if args.Profile == "" {
		return errToolResult("profile is required (slop_panic, slop_rounding, stateful_closure, clean)")
	}
	solver, err := hunter.BuiltinDemoSolver(args.Profile)
	if err != nil {
		return errToolResult(err.Error())
	}
	finding, err := hunter.HuntAMM(solver, nil, args.ArenaPkgPath, args.SubID)
	if err != nil {
		return errToolResult(err.Error())
	}
	return jsonToolResult(finding)
}

func registeredTools() []toolSpec {
	return []toolSpec{
		{
			Name:        "breakpay_chain_status",
			Description: "Query live Gno.land Onyx/mainnet Tendermint2 node status and block height.",
			InputSchema: map[string]any{"type": "object", "properties": map[string]any{}},
		},
		{
			Name:        "breakpay_inspect_arena",
			Description: "Fetch live gnoweb Render() output for BreakPay Arena, a specific Live Guard, or a Glass Cage bounty.",
			InputSchema: map[string]any{
				"type": "object",
				"properties": map[string]any{
					"realm_pkg_path": map[string]any{"type": "string"},
					"render_path":    map[string]any{"type": "string"},
				},
			},
		},
		{
			Name:        "breakpay_compute_commit",
			Description: "Compute the domain-separated SHA-256 anti-front-running commit hash matching gno.land/p/breakpay/core.",
			InputSchema: map[string]any{
				"type":     "object",
				"required": []string{"sub_id", "breaker", "salt", "input"},
				"properties": map[string]any{
					"sub_id":  map[string]any{"type": "integer"},
					"breaker": map[string]any{"type": "string"},
					"salt":    map[string]any{"type": "string"},
					"input":   map[string]any{"type": "string"},
				},
			},
		},
		{
			Name:        "breakpay_hunt_amm_slop",
			Description: "Run the deterministic adversarial AMM corpus hunter to discover counter-examples and generate a ready-to-broadcast gnokey BreakFast command.",
			InputSchema: map[string]any{
				"type":     "object",
				"required": []string{"profile"},
				"properties": map[string]any{
					"profile":        map[string]any{"type": "string"},
					"arena_pkg_path": map[string]any{"type": "string"},
					"sub_id":         map[string]any{"type": "integer"},
				},
			},
		},
	}
}

func okResp(id json.RawMessage, result any) rpcResponse {
	return rpcResponse{JSONRPC: "2.0", ID: id, Result: result}
}

func errToolResult(msg string) toolCallResult {
	return toolCallResult{
		IsError: true,
		Content: []toolTextContent{{Type: "text", Text: msg}},
	}
}

func jsonToolResult(v any) toolCallResult {
	b, err := json.Marshal(v)
	if err != nil {
		return errToolResult(errors.Join(errors.New("marshal result"), err).Error())
	}
	return toolCallResult{Content: []toolTextContent{{Type: "text", Text: string(b)}}}
}
