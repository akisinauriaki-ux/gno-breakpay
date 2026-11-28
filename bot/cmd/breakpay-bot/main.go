// Command breakpay-bot is BreakPay's pure-stdlib Go 1.26 companion CLI &
// JSON-RPC 2.0 MCP server for inspecting live Onyx testnet arenas, fuzzing
// /p/ AMM solvers for counter-examples, and computing commit-reveal hashes.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/breakpay/breakpay-bot/internal/abci"
	"github.com/breakpay/breakpay-bot/internal/domain"
	"github.com/breakpay/breakpay-bot/internal/hunter"
	"github.com/breakpay/breakpay-bot/internal/mcp"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	code := run(ctx, os.Args[1:], os.Stdin, os.Stdout, os.Stderr)
	stop()
	os.Exit(code)
}

func run(ctx context.Context, args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		printUsage(stderr)
		return 2
	}
	var err error
	switch args[0] {
	case "status":
		err = cmdStatus(ctx, args[1:], stdout)
	case "inspect":
		err = cmdInspect(ctx, args[1:], stdout)
	case "commit":
		err = cmdCommit(args[1:], stdout)
	case "hunt":
		err = cmdHunt(args[1:], stdout)
	case "mcp":
		err = cmdMCP(ctx, args[1:], stdin, stdout)
	case "-h", "--help", "help":
		printUsage(stdout)
		return 0
	default:
		fmt.Fprintf(stderr, "unknown subcommand %q\n", args[0])
		printUsage(stderr)
		return 2
	}
	if err != nil {
		fmt.Fprintf(stderr, "breakpay-bot: %v\n", err)
		return 1
	}
	return 0
}

func cmdStatus(ctx context.Context, args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("status", flag.ContinueOnError)
	rpcURL := fs.String("rpc", abci.DefaultRPCURL, "Gno.land Tendermint2 RPC endpoint")
	timeout := fs.Duration("timeout", abci.DefaultTimeout, "request timeout")
	if err := fs.Parse(args); err != nil {
		return err
	}
	client, err := abci.NewClient(*rpcURL, nil)
	if err != nil {
		return err
	}
	reqCtx, cancel := context.WithTimeout(ctx, *timeout)
	defer cancel()

	st, err := client.Status(reqCtx)
	if err != nil {
		return err
	}
	return writePrettyJSON(stdout, st)
}

func cmdInspect(ctx context.Context, args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("inspect", flag.ContinueOnError)
	rpcURL := fs.String("rpc", abci.DefaultRPCURL, "Gno.land Tendermint2 RPC endpoint")
	realm := fs.String("realm", "gno.land/r/breakpay/arena", "target BreakPay realm path")
	renderPath := fs.String("path", "", "Render() subpath (e.g. guard/1 or bounty/1)")
	timeout := fs.Duration("timeout", abci.DefaultTimeout, "request timeout")
	if err := fs.Parse(args); err != nil {
		return err
	}
	client, err := abci.NewClient(*rpcURL, nil)
	if err != nil {
		return err
	}
	reqCtx, cancel := context.WithTimeout(ctx, *timeout)
	defer cancel()

	md, err := client.QueryRender(reqCtx, *realm, *renderPath)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(stdout, md)
	return err
}

func cmdCommit(args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("commit", flag.ContinueOnError)
	subID := fs.Uint64("sub", 0, "submission ID")
	breaker := fs.String("breaker", "", "breaker g1... Bech32 address")
	salt := fs.String("salt", "", "secret salt")
	input := fs.String("input", "", "counter-example input")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *subID == 0 {
		return errors.New("sub must be >= 1")
	}
	hash, err := domain.ComputeCommitHash(*subID, *breaker, *salt, *input)
	if err != nil {
		return err
	}
	return writePrettyJSON(stdout, map[string]any{
		"sub_id":      *subID,
		"breaker":     *breaker,
		"commit_hash": hash,
	})
}

func cmdHunt(args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("hunt", flag.ContinueOnError)
	profile := fs.String("profile", "slop_panic", "demo solver profile: slop_panic | slop_rounding | stateful_closure | clean")
	arenaPath := fs.String("arena", "gno.land/r/breakpay/arena", "BreakPay arena realm path")
	subID := fs.Uint64("sub", 1, "target submission ID")
	if err := fs.Parse(args); err != nil {
		return err
	}
	solver, err := hunter.BuiltinDemoSolver(*profile)
	if err != nil {
		return err
	}
	finding, err := hunter.HuntAMM(solver, nil, *arenaPath, *subID)
	if err != nil {
		return err
	}
	return writePrettyJSON(stdout, finding)
}

func cmdMCP(ctx context.Context, args []string, stdin io.Reader, stdout io.Writer) error {
	fs := flag.NewFlagSet("mcp", flag.ContinueOnError)
	rpcURL := fs.String("rpc", abci.DefaultRPCURL, "Gno.land Tendermint2 RPC endpoint")
	if err := fs.Parse(args); err != nil {
		return err
	}
	client, err := abci.NewClient(*rpcURL, nil)
	if err != nil {
		return err
	}
	return mcp.NewServer(client).Serve(ctx, stdin, stdout)
}

func writePrettyJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	return enc.Encode(v)
}

func printUsage(w io.Writer) {
	_, _ = fmt.Fprintf(w, `breakpay-bot — BreakPay Companion CLI & MCP Server (Go 1.26)

Usage:
  breakpay-bot status  [-rpc URL] [-timeout 10s]
  breakpay-bot inspect [-rpc URL] [-realm PATH] [-path SUBPATH]
  breakpay-bot commit  -sub ID -breaker ADDR -salt SALT -input INPUT
  breakpay-bot hunt    [-profile slop_panic|slop_rounding|stateful_closure|clean] [-arena PATH] [-sub ID]
  breakpay-bot mcp     [-rpc URL]   # stdio JSON-RPC 2.0 MCP server for Claude Code / Cursor / Gemini CLI
`)
}
