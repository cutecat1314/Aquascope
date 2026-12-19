# Verify a built libmihomo.so: ELF machine, exported bridge symbols, size, and
# (for release builds) the absence of debug sections.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/verify_so.ps1 -SoPath build/arm64/libmihomo.so
#
param(
    [Parameter(Mandatory = $true)][string]$SoPath,
    [string]$SdkRoot = $env:DEVECO_SDK_HOME,
    [switch]$Release
)

$ErrorActionPreference = 'Stop'
$failures = New-Object System.Collections.Generic.List[string]

function Check([bool]$Condition, [string]$What) {
    if ($Condition) { Write-Host "ok $What" } else { $failures.Add($What); Write-Host "FAIL: $What" }
}

if (-not (Test-Path $SoPath)) { Write-Host "FAIL: artifact not found: $SoPath"; exit 1 }
$artifact = Get-Item $SoPath
if (-not $SdkRoot) { Write-Host 'FAIL: DEVECO_SDK_HOME is empty'; exit 1 }
$llvmBin = Join-Path $SdkRoot 'default\openharmony\native\llvm\bin'
$readelf = Join-Path $llvmBin 'llvm-readelf.exe'
$nm = Join-Path $llvmBin 'llvm-nm.exe'
foreach ($tool in @($readelf, $nm)) {
    if (-not (Test-Path $tool)) { Write-Host "FAIL: missing LLVM tool $tool"; exit 1 }
}

# --- 1. ELF header -----------------------------------------------------------
$header = & $readelf --file-header $SoPath 2>&1 | Out-String
$machine = ($header -split "`n" | Where-Object { $_ -match 'Machine:' } | Select-Object -First 1)
Check ($machine -match 'AArch64') "ELF machine is AArch64 ($($machine.Trim()))"
Check ($header -match 'ELF64') 'ELF class is 64-bit'
Check ($header -match 'DYN') 'ELF type is DYN (position independent shared object)'

# --- 2. exported bridge symbols ---------------------------------------------
$symbols = (& $nm -D --defined-only $SoPath 2>&1 | Out-String)
$required = @(
    'mihomo_version', 'mihomo_build_info', 'mihomo_init', 'mihomo_start',
    'mihomo_stop', 'mihomo_is_running', 'mihomo_last_error', 'mihomo_free_string',
    'mihomo_set_log_level'
)
foreach ($symbol in $required) {
    # llvm-nm prints "<addr> T <name>"; match the trailing symbol name exactly.
    Check ($symbols -match "(?m)\s$symbol\s*$") "exports $symbol"
}
Check ($symbols -match '_cgo_') 'links libc through cgo (expected for c-shared)'

# --- 3. dynamic dependencies -------------------------------------------------
$dynamic = & $readelf --dynamic $SoPath 2>&1 | Out-String
$needed = [regex]::Matches($dynamic, 'NEEDED.*?\[(.*?)\]') | ForEach-Object { $_.Groups[1].Value }
Write-Host ("INFO needed libraries: {0}" -f (($needed | Sort-Object -Unique) -join ', '))
$unexpected = $needed | Where-Object { $_ -notmatch '^lib(c|dl|m|z|log|resolv)\.so' -and $_ -notmatch '^libgo' }
Check (-not $unexpected) "no unexpected dynamic dependencies ($($unexpected -join ', '))"

# --- 4. debug sections (release must be stripped) ----------------------------
$relocations = & $readelf --relocations $SoPath 2>&1 | Out-String
Check ($relocations -notmatch 'R_AARCH64_TLS_TPREL64') 'no initial-exec TLS (OHOS dlopen rejects it)'
Check ($relocations -match 'R_AARCH64_TLSDESC') 'general-dynamic TLS descriptor for OHOS dlopen'
$sections = & $readelf --sections $SoPath 2>&1 | Out-String
$debugSections = [regex]::Matches($sections, '\.(debug_[a-z_]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
if ($Release) {
    Check (-not $debugSections) "release artifact carries no debug sections ($($debugSections -join ', '))"
} else {
    Write-Host ("INFO debug sections present: {0}" -f (($debugSections -join ', ')))
}

# --- 5. not stripped by accident --------------------------------------------
$fileSize = $artifact.Length
Check ($fileSize -gt 5MB) "artifact is a full Go kernel, not a stub ($([math]::Round($fileSize / 1MB, 1)) MB)"
Write-Host ("INFO artifact {0} sha256={1}" -f $artifact.Name, (Get-FileHash -Algorithm SHA256 -LiteralPath $SoPath).Hash.ToLower())

if ($failures.Count -gt 0) {
    Write-Host "VERIFY_SO_FAILED failures=$($failures.Count)"
    exit 1
}
Write-Host 'VERIFY_SO_OK'
exit 0
