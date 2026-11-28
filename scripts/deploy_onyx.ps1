# Ordered deployment script for Gno.land Onyx Testnet (chainID: onyx-1)
# Usage:
#   1. Create & fund a gnokey account via https://onyx.testnets.gno.land/faucet
#   2. Run .\scripts\set_namespace.ps1 -FromNamespace breakpay -ToNamespace <your_g1_or_username>
#   3. Run .\scripts\deploy_onyx.ps1 -KeyName <your_key> -Namespace <your_g1_or_username>
param(
    [Parameter(Mandatory = $true)][string]$KeyName,
    [Parameter(Mandatory = $true)][string]$Namespace,
    [string]$Remote = "https://rpc.onyx.testnets.gno.land:443",
    [string]$ChainID = "onyx-1",
    [string]$GnokeyExe = "C:\Users\akisi\go\bin\gnokey.exe",
    [string]$GasFee = "1000000ugnot",
    [string]$GasWanted = "10000000"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot

$deployOrder = @(
    @{ Path = "gno.land/p/$Namespace/core";            Dir = "gno.land\p\breakpay\core" },
    @{ Path = "gno.land/p/$Namespace/demo_solvers";    Dir = "gno.land\p\breakpay\demo_solvers" },
    @{ Path = "gno.land/r/$Namespace/demo_escrow";     Dir = "gno.land\r\breakpay\demo_escrow" },
    @{ Path = "gno.land/r/$Namespace/demo_agentvault"; Dir = "gno.land\r\breakpay\demo_agentvault" },
    @{ Path = "gno.land/r/$Namespace/arena";           Dir = "gno.land\r\breakpay\arena" },
    @{ Path = "gno.land/r/$Namespace/demo";            Dir = "gno.land\r\breakpay\demo" }
)

foreach ($pkg in $deployOrder) {
    $fullDir = Join-Path $repoRoot $pkg.Dir
    Write-Host "`nDeploying $($pkg.Path) from $fullDir ..." -ForegroundColor Cyan
    & $GnokeyExe maketx addpkg `
        -pkgpath $pkg.Path `
        -pkgdir $fullDir `
        -gas-fee $GasFee `
        -gas-wanted $GasWanted `
        -broadcast `
        -chainid $ChainID `
        -remote $Remote `
        $KeyName
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Deployment failed at $($pkg.Path)" -ForegroundColor Red
        exit 1
    }
}

Write-Host "`nAll 5 BreakPay packages deployed cleanly to Onyx ($ChainID)!" -ForegroundColor Green
Write-Host "Open live gnoweb UI: https://onyx.testnets.gno.land/r/$Namespace/arena" -ForegroundColor Yellow
