<#
.SYNOPSIS
  Optimized Native AOT publish of Letters (WinUI 3) into winui3\dist\.
.EXAMPLE
  .\build.ps1                 # Native AOT, self-contained, this machine's arch -> dist\
  .\build.ps1 -Arch x64
  .\build.ps1 -Plain          # comparison: plain framework-dependent JIT build -> dist-plain\
  .\build.ps1 -NoSwap         # build only, to test it before it replaces dist\
#>
param(
  [ValidateSet('arm64', 'x64')] [string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or (Get-CimInstance Win32_Processor).Architecture -eq 12) { 'arm64' } else { 'x64' }),
  [switch]$Plain,
  [switch]$NoSwap
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$proj = Join-Path $root 'Letters\Letters.csproj'
$platform = if ($Arch -eq 'arm64') { 'ARM64' } else { 'x64' }

# The ILC linker step locates MSVC via vswhere.exe, which is not on PATH by default.
$vsInstaller = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer"
if ((Test-Path $vsInstaller) -and ($env:PATH -notlike "*$vsInstaller*")) { $env:PATH = "$vsInstaller;$env:PATH" }

if ($Plain) {
  $out = Join-Path $root 'dist-plain'
  $props = @('-p:PublishAot=false', '-p:SelfContained=false', '-p:WindowsAppSDKSelfContained=true',
             '-p:PublishTrimmed=false', '-p:LettersPlain=true')
} else {
  $out = Join-Path $root 'dist'
  $props = @()
}
$new = Join-Path $root "Letters\obj\$(Split-Path $out -Leaf)-new"
$old = Join-Path $root "Letters\obj\$(Split-Path $out -Leaf)-old"
if (Test-Path $new) { Remove-Item -Recurse -Force $new }

dotnet publish $proj -c Release -r "win-$Arch" "-p:Platform=$platform" -o $new @props
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)" }
if ($NoSwap) { "Built, not swapped in: $new"; return }

# Swap the finished build in. A running Letters keeps its files: Windows lets them be moved, only not deleted.
Remove-Item -Recurse -Force $old -ErrorAction SilentlyContinue
if (Test-Path $out) {
  $aside = Join-Path $old (Get-Date -Format yyyyMMdd-HHmmss)
  New-Item -ItemType Directory -Force $aside | Out-Null
  Get-ChildItem $out -Force | Move-Item -Destination $aside
}
New-Item -ItemType Directory -Force $out | Out-Null
Get-ChildItem $new -Force | Move-Item -Destination $out
Remove-Item -Recurse -Force $new
Remove-Item -Recurse -Force $old -ErrorAction SilentlyContinue

$files = Get-ChildItem $out -Recurse -File
$exe = Get-Item (Join-Path $out 'Letters.exe')
'{0}: Letters.exe {1:N2} MB, folder {2:N2} MB, {3} files' -f $out, ($exe.Length / 1MB), (($files | Measure-Object Length -Sum).Sum / 1MB), $files.Count
