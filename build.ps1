param(
    [string]$GoExe = ''
)

$ErrorActionPreference = 'Stop'
$root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$helperDir = Join-Path $root 'helper'
$buildDir = Join-Path $root 'build'
$distDir = Join-Path $root 'dist'
$ps1 = Join-Path $root 'ModemSuperPassPanel.ps1'
$launcher = Join-Path $root 'Launcher.cs'
$autofillSource = Join-Path $root 'BrowserAutofill.cs'
$manifest = Join-Path $root 'app.manifest'

function Resolve-GoExe {
    param([string]$Explicit)
    if ($Explicit) {
        if (-not (Test-Path -LiteralPath $Explicit)) { throw "Go executable not found: $Explicit" }
        return (Resolve-Path -LiteralPath $Explicit).Path
    }
    $cmd = Get-Command go -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Go\bin\go.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Go\bin\go.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Go\bin\go.exe')
    )
    foreach ($p in $candidates) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    throw 'Go 1.21+ was not found. Install Go or pass -GoExe <path-to-go.exe>.'
}

if (-not (Test-Path -LiteralPath $ps1)) { throw "Missing file: $ps1" }
if (-not (Test-Path -LiteralPath $launcher)) { throw "Missing file: $launcher" }
if (-not (Test-Path -LiteralPath $autofillSource)) { throw "Missing file: $autofillSource" }
if (-not (Test-Path -LiteralPath $manifest)) { throw "Missing file: $manifest" }
if (-not (Test-Path -LiteralPath (Join-Path $helperDir 'main.go'))) { throw "Missing file: helper/main.go" }

New-Item -ItemType Directory -Force -Path $buildDir, $distDir | Out-Null
$go = Resolve-GoExe $GoExe
$helperOut = Join-Path $buildDir 'modem-superpass.exe'

$oldGoos = $env:GOOS
$oldGoarch = $env:GOARCH
$oldCgo = $env:CGO_ENABLED
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    Push-Location $helperDir
    try {
        & $go build -trimpath -buildvcs=false -ldflags '-s -w' -o $helperOut .
        $goExit = $LASTEXITCODE
    } finally {
        Pop-Location
    }
} finally {
    if ($null -eq $oldGoos) { Remove-Item Env:GOOS -ErrorAction SilentlyContinue } else { $env:GOOS = $oldGoos }
    if ($null -eq $oldGoarch) { Remove-Item Env:GOARCH -ErrorAction SilentlyContinue } else { $env:GOARCH = $oldGoarch }
    if ($null -eq $oldCgo) { Remove-Item Env:CGO_ENABLED -ErrorAction SilentlyContinue } else { $env:CGO_ENABLED = $oldCgo }
}
if ($goExit -ne 0) { throw "go build failed with exit code $goExit" }

$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework csc.exe was not found.' }

$autofillOut = Join-Path $buildDir 'modem-autofill.exe'
Remove-Item -LiteralPath $autofillOut -Force -ErrorAction SilentlyContinue
& $csc /nologo /target:exe /platform:anycpu /optimize+ "/out:$autofillOut" /r:System.dll /r:System.Core.dll /r:System.Web.Extensions.dll $autofillSource
$autofillExit = $LASTEXITCODE
if ($autofillExit -ne 0 -or -not (Test-Path -LiteralPath $autofillOut)) { throw "autofill csc build failed with exit code $autofillExit" }

$outExe = Join-Path $distDir 'ModemSuperPassPanel.exe'
Remove-Item -LiteralPath $outExe -Force -ErrorAction SilentlyContinue
& $csc /nologo /target:winexe /platform:anycpu "/win32manifest:$manifest" "/out:$outExe" /r:System.Windows.Forms.dll "/resource:$ps1,ModemSuperPassPanel.ps1" "/resource:$helperOut,modem-superpass.exe" "/resource:$autofillOut,modem-autofill.exe" $launcher
$cscExit = $LASTEXITCODE
if ($cscExit -ne 0 -or -not (Test-Path -LiteralPath $outExe)) { throw "csc build failed with exit code $cscExit" }

$size = (Get-Item -LiteralPath $outExe).Length
$hash = (Get-FileHash -LiteralPath $outExe -Algorithm SHA256).Hash
Write-Host ("Built: {0} ({1} bytes)" -f $outExe, $size)
Write-Host ("SHA256: {0}" -f $hash)
