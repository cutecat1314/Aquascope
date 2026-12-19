# Lists the REST routes registered by the pinned mihomo kernel source.
# Read-only: it only prints source lines so the interface difference record can cite them.
param(
    [string]$SourceRoot = (Join-Path $PSScriptRoot '..\.tools\src\mihomo')
)

$routeDir = Join-Path $SourceRoot 'hub\route'
if (-not (Test-Path -LiteralPath $routeDir)) {
    Write-Output ("ROUTE_SRC_MISSING {0}" -f $routeDir)
    exit 1
}

$pattern = 'r\.(Get|Post|Put|Patch|Delete)\('
$total = 0
Get-ChildItem -LiteralPath $routeDir -Filter *.go | Sort-Object Name | ForEach-Object {
    $file = $_.Name
    Select-String -LiteralPath $_.FullName -Pattern $pattern | ForEach-Object {
        $script:total++
        Write-Output ("{0}:{1}: {2}" -f $file, $_.LineNumber, $_.Line.Trim())
    }
}
Write-Output ("ROUTE_COUNT {0}" -f $total)
