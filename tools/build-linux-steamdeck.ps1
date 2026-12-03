<#
Build the Linux AppImage inside an Ubuntu 22.04 container.

This keeps the packaged runner and launcher on an older glibc baseline than a
rolling/current desktop build host. SteamOS 3.x systems that reject newer
GLIBC_2.38+ symbols should be able to load binaries built this way.

Usage:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File `
    tools\build-linux-steamdeck.ps1 -Version 0.4.4
#>
param(
  [string]$Version = '0.8.2',
  [int]$Jobs = 0,
  [string]$Image = 'mph-linux-release14-ccache:ubuntu22.04',
  [string]$Out = 'release-linux-steamdeck',
  [string]$NdsrecompRoot = 'ndsrecomp',
  [string]$RecompUiRoot = 'ndsrecomp\third_party\recomp-ui',
  [string]$ShardCacheDir = 'release-shard-cache-linux',
  [ValidateSet('HLE', 'LLE')]
  [string]$MathImplementation = 'HLE',
  [switch]$AllowNoShardCache,
  [switch]$SkipOverlayToolchain,
  [switch]$NoPackage,
  [switch]$SkipImageBuild,
  [string]$CompilerCacheDir = '',
  [string]$CompilerCacheMaxSize = '40G',
  [switch]$NoCompilerCache
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Resolve-HostPath([string]$Path) {
  if ([IO.Path]::IsPathRooted($Path)) {
    $full = [IO.Path]::GetFullPath($Path)
  } else {
    $full = [IO.Path]::GetFullPath((Join-Path $root $Path))
  }
  $item = Get-Item -LiteralPath $full
  if ($item.LinkType -and $item.Target) {
    return [IO.Path]::GetFullPath($item.Target)
  }
  if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
      (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    $drive = $full.Substring(0, 1).ToLowerInvariant()
    $tail = $full.Substring(2).Replace('\', '/')
    $wslPath = "/mnt/$drive$tail"
    $wslResolved = (& wsl.exe readlink -f $wslPath).Trim()
    if ($wslResolved) {
      if ($wslResolved -match '^/mnt/([a-zA-Z])/(.*)$') {
        $winResolved = "$($Matches[1].ToUpperInvariant()):\$($Matches[2].Replace('/', '\'))"
      } else {
        $winResolved = (& wsl.exe wslpath -w $wslResolved).Trim()
      }
      if (Test-Path -LiteralPath $winResolved) {
        return (Get-Item -LiteralPath $winResolved).FullName
      }
    }
  }
  return $item.FullName
}

$frameworkRoot = Resolve-HostPath $NdsrecompRoot
$recompUiRoot = Resolve-HostPath $RecompUiRoot

if (-not (Test-Path -LiteralPath (Join-Path $root 'Metroid Prime Hunters.nds'))) {
  throw "Verified ROM missing from repo root: $(Join-Path $root 'Metroid Prime Hunters.nds')"
}

if ($Jobs -le 0) {
  $Jobs = [Math]::Max(1, [Environment]::ProcessorCount - 2)
}

$buildArgs = @(
  'bash', 'tools/build-linux.sh',
  '--version', $Version,
  '--jobs', [string]$Jobs,
  '--math-implementation', $MathImplementation,
  '--out', "/work/mph/$Out",
  '--ndsrecomp-root', '/work/ndsrecomp',
  '--recomp-ui-root', '/work/recomp-ui',
  '--shard-cache', ("/work/mph/{0}" -f $ShardCacheDir.Replace('\', '/')),
  '--build-flavor', 'steamdeck'
)
if ($NoPackage) {
  $buildArgs += '--no-package'
}
if ($AllowNoShardCache) {
  $buildArgs += '--allow-no-shard-cache'
}
if ($SkipOverlayToolchain) {
  $buildArgs += '--skip-overlay-toolchain'
}

# The image (pinned release toolchain + ccache), the /work mounts, the
# persistent compiler cache and the framework git build-id mounts are defined
# once in run-linux-release-container.ps1.
$containerArgs = @{
  Command = $buildArgs
  RepoRoot = $root
  NdsrecompRoot = $frameworkRoot
  RecompUiRoot = $recompUiRoot
  Image = $Image
  SkipImageBuild = $SkipImageBuild
  CompilerCacheDir = $CompilerCacheDir
  CompilerCacheMaxSize = $CompilerCacheMaxSize
  NoCompilerCache = $NoCompilerCache
}
& (Join-Path $PSScriptRoot 'run-linux-release-container.ps1') @containerArgs
if ($LASTEXITCODE -ne 0) { throw 'Containerized Linux build failed.' }
