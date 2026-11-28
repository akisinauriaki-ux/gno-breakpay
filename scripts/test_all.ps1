# Runs gno lint + gno test -v -print-runtime-metrics across all 5 BreakPay packages
# using the exact chain/onyx GnoVM compiler.
param(
    [string]$GnoExe = "C:\Users\akisi\go\bin\gno.exe",
    [string]$GnoRoot = "C:\Users\akisi\go\gno-onyx"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$pkgs = @(
    "gno.land\p\breakpay\core",
    "gno.land\p\breakpay\demo_solvers",
    "gno.land\r\breakpay\demo_escrow",
    "gno.land\r\breakpay\demo_agentvault",
    "gno.land\r\breakpay\arena",
    "gno.land\r\breakpay\demo"
)

$failed = 0
foreach ($p in $pkgs) {
    $dir = Join-Path $repoRoot $p
    Write-Host "`n================ LINT + TEST: $p ================" -ForegroundColor Cyan
    & $GnoExe lint -C $dir -root-dir $GnoRoot .
    if ($LASTEXITCODE -ne 0) { $failed++; continue }
    & $GnoExe test -C $dir -v -print-runtime-metrics -root-dir $GnoRoot .
    if ($LASTEXITCODE -ne 0) { $failed++ }
}

if ($failed -gt 0) {
    Write-Host "`nFAILED PACKAGES: $failed" -ForegroundColor Red
    exit 1
}
Write-Host "`nALL 6 BREAKPAY PACKAGES PASSED ONYX LINT + ADVERSARIAL TESTS!" -ForegroundColor Green
