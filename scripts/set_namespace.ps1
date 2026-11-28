# Switches all BreakPay package import paths & gnomod.toml modules cleanly
# between local namespace ("breakpay") and your live Onyx testnet namespace
# (either your g1... Bech32 address or registered username).
param(
    [Parameter(Mandatory = $true)][string]$FromNamespace,
    [Parameter(Mandatory = $true)][string]$ToNamespace
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$files = Get-ChildItem -Path (Join-Path $repoRoot "gno.land") -Recurse -File |
    Where-Object { $_.Extension -in ".gno", ".toml" }
$files += Get-ChildItem -Path (Join-Path $repoRoot "maketx") -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -eq ".gno" }

foreach ($f in $files) {
    $text = Get-Content -Raw -Path $f.FullName
    $updated = $text.Replace("gno.land/p/$FromNamespace/", "gno.land/p/$ToNamespace/")
    $updated = $updated.Replace("gno.land/r/$FromNamespace/", "gno.land/r/$ToNamespace/")
    if ($updated -ne $text) {
        Set-Content -NoNewline -Path $f.FullName -Value $updated
        Write-Host "Updated: $($f.FullName)"
    }
}
Write-Host "Namespace switch complete: $FromNamespace -> $ToNamespace" -ForegroundColor Green
