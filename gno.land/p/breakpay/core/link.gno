package core

import (
	"net/url"
	"strings"
)

// TxCallURL constructs a gnoweb-compatible Onyx transaction link
// (`<relRealmPath>$help&func=<fn>&k=v...`) matching gno.land/p/moul/txlink/v0
// with zero external package dependencies.
func TxCallURL(relRealmPath string, fn string, kvArgs ...string) string {
	if len(kvArgs)%2 != 0 {
		panic("odd number of txlink arguments")
	}
	base := relRealmPath + "$help&func=" + url.QueryEscape(fn)
	if len(kvArgs) == 0 {
		return base
	}
	vals := url.Values{}
	for i := 0; i < len(kvArgs); i += 2 {
		vals.Add(kvArgs[i], kvArgs[i+1])
	}
	return base + "&" + vals.Encode()
}

// EscapeMDCell neutralizes Markdown table delimiters and newlines inside
// untrusted user-provided text rendered in gnoweb tables.
func EscapeMDCell(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "\\|")
	if len(s) > 96 {
		return s[:93] + "..."
	}
	return s
}

// ShortAddr renders a compact readable prefix..suffix Bech32 address.
func ShortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
