<#
Package a completed Metroid Prime Hunters Recomp Windows release.

The ZIP contains the portable recomp-ui launcher, the title runner with EVERY
content-validated bank compiled in (verified against CMakeLists.txt by
tools/verify_bank_inventory.ps1 and recorded in bank-manifest.txt), launcher
assets, game config, documentation, and MinGW/SDL dependencies. ROMs,
BIOS/firmware, saves, raw captures, and generated source are never staged.

Build the runner and launcher first, then run:

  powershell -File tools\make_release.ps1 -Version 0.1.0 `
    -RunnerBuildDir ndsrecomp\runner\build-mph-release `
    -LauncherBuildDir launcher\recomp-ui\build-release
#>
param(
  [Parameter(Mandatory = $true)][string]$Version,
  [string]$RunnerBuildDir = 'ndsrecomp\runner\build-mph-release',
  [string]$LauncherBuildDir = 'launcher\recomp-ui\build-release',
  # Optional paired inputs for the separately compiled faithful launcher/runner.
  [string]$ReferenceRunnerBuildDir = '',
  [string]$ReferenceLauncherBuildDir = '',
  [string]$RuntimeBinDir = 'C:\msys64\mingw64\bin',
  [ValidateSet('SDL3', 'SDL2')]
  [string]$SdlBackend = 'SDL3',
  # Inputs for the bundled live-overlay (tcc) toolchain. $NdsrecompRoot is
  # relative to the repo root; $RecompilerBuildDir is relative to that.
  [string]$NdsrecompRoot = 'ndsrecomp',
  [string]$RecompUiRoot = 'ndsrecomp\third_party\recomp-ui',
  [string]$RecompilerBuildDir = 'recompiler\build',
  [switch]$SkipOverlayToolchain,
  # Developer-built native shard cache produced by
  # tools\build_release_shard_cache.ps1. Relative paths are resolved against
  # the repo root.
  [string]$ShardCacheDir = 'release-shard-cache',
  # Deprecated: routine releases no longer require shard performance gate JSON.
  [string]$ShardPerformanceGate = '',
  # Deprecated: performance-gate staging is disabled by project validation policy.
  [switch]$StageForShardPerformanceGate,
  [string]$Gcc = 'C:\msys64\mingw64\bin\gcc.exe',
  [string]$PythonExe = '',
  # Ship without a prebuilt shard cache. Off by default: a cache-less package
  # makes every player's first visit to every area run interpreted.
  [switch]$AllowNoShardCache
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ($StageForShardPerformanceGate) {
  throw '-StageForShardPerformanceGate is disabled by project validation policy. Run only artifact packaging checks unless the user explicitly requests a performance gate.'
}

# Directory parameters are documented as repo-root-relative, but an absolute
# path is the natural thing to pass when the runner or framework lives in a
# sibling worktree. Join-Path does not collapse an absolute second argument
# (it yields "F:\repo\F:\other"), so GetFullPath then throws
# "The given path's format is not supported". tools\build_release_shard_cache.ps1
# already resolves both forms; do the same here so the two scripts agree.
function Resolve-UnderRoot([string]$value, [string]$base) {
  if ([IO.Path]::IsPathRooted($value)) { return [IO.Path]::GetFullPath($value) }
  return [IO.Path]::GetFullPath((Join-Path $base $value))
}

$runnerBuild = Resolve-UnderRoot $RunnerBuildDir $root
$launcherBuild = Resolve-UnderRoot $LauncherBuildDir $root
$runner = Join-Path $runnerBuild 'nds_runner.exe'
$launcher = Join-Path $launcherBuild 'mph-recomp-ui.exe'
$assets = Join-Path $launcherBuild 'assets'
$referenceRunner = ''
$referenceLauncher = ''
if ([bool]$ReferenceRunnerBuildDir -ne [bool]$ReferenceLauncherBuildDir) {
  throw 'ReferenceRunnerBuildDir and ReferenceLauncherBuildDir must be supplied together.'
}
if ($ReferenceRunnerBuildDir) {
  $referenceRunner = Join-Path (Resolve-UnderRoot $ReferenceRunnerBuildDir $root) 'nds_runner.exe'
  $referenceLauncher = Join-Path (Resolve-UnderRoot $ReferenceLauncherBuildDir $root) 'mph-recomp-ui.exe'
  foreach ($requiredReference in @($referenceRunner, $referenceLauncher)) {
    if (-not (Test-Path -LiteralPath $requiredReference -PathType Leaf)) {
      throw "Reference release input missing: $requiredReference"
    }
  }
  $referenceLauncherText = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($referenceLauncher))
  if (-not $referenceLauncherText.Contains('nds_runner_lle.exe')) {
    throw 'Reference launcher must be built with NDS_RUNNER_FILENAME=nds_runner_lle.exe.'
  }
  if ((Get-FileHash -LiteralPath $referenceRunner -Algorithm SHA256).Hash -eq
      (Get-FileHash -LiteralPath $runner -Algorithm SHA256).Hash) {
    throw 'Reference runner must be a separately built faithful executable.'
  }
}


foreach ($required in @($runner, $launcher, $assets)) {
  if (-not (Test-Path -LiteralPath $required)) {
    throw "Release input missing: $required"
  }
}

$frameworkForPin = Resolve-UnderRoot $NdsrecompRoot $root
$frameworkPinMatch = [regex]::Match(
  (Get-Content -LiteralPath (Join-Path $root 'game.toml') -Raw),
  '(?m)^\s*pin\s*=\s*"([0-9a-f]{40})"\s*$')
if (-not $frameworkPinMatch.Success) { throw 'Missing ndsrecomp framework pin.' }
$frameworkPin = $frameworkPinMatch.Groups[1].Value
$indexedFramework = (git -C $root rev-parse ':ndsrecomp').Trim()
if ($LASTEXITCODE -ne 0) { throw 'The ndsrecomp engine submodule is not pinned.' }
$checkedFramework = (git -C $frameworkForPin rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $indexedFramework -ne $frameworkPin -or
    $checkedFramework -ne $frameworkPin) {
  throw 'The engine checkout and submodule must match the game.toml release pin.'
}

# A runner missing generated banks is functional but slow: the FMV bank
# alone is worth ~2x on the opening movies, the ARM7 MP banks ~60 vs ~40 FPS
# in local multiplayer, and the ingested coverage banks cover the rest.
# v0.4.12/v0.4.13/v0.5.0 all shipped without the 63 coverage banks because
# this check used to be a single grep for "mph_arm9_fmv_runtime", which
# passes even when every other bank is absent. Assert the FULL inventory
# declared by CMakeLists.txt instead; the FMV check is kept inside it.
# Dot-sourcing runs the verifier's param() block in THIS scope, which
# clobbers $runner/$root-adjacent names with empty strings (PowerShell
# variables are case-insensitive). Re-derive the paths afterwards.
. (Join-Path $PSScriptRoot 'verify_bank_inventory.ps1')
# Shard toolchain surface + provider identity. Defined once and shared with
# tools\build_release_shard_cache.ps1 so the builder and the packager cannot
# disagree about what a shipped shard was built against. (No param() block in
# there, so this dot-source is safe.)
. (Join-Path $PSScriptRoot 'overlay_shard_common.ps1')
$root = Split-Path -Parent $PSScriptRoot
$runner = Join-Path (Resolve-UnderRoot $RunnerBuildDir $root) 'nds_runner.exe'
$bankInventory = Test-MphBankInventory -Runner $runner -RepoRoot $root
if ($referenceRunner) {
  $null = Test-MphBankInventory -Runner $referenceRunner -RepoRoot $root
}

$projectText = Get-Content (Join-Path $root 'CMakeLists.txt') -Raw
if ($projectText -notmatch
    "project\(MetroidPrimeHuntersRecomp VERSION $([regex]::Escape($Version)) ") {
  throw "CMake project version does not match release $Version."
}

$out = Join-Path $root 'release-stage'
$stageName = "MetroidPrimeHuntersRecomp-windows-x64-v$Version"
$stage = Join-Path $out $stageName
$zip = Join-Path $out "$stageName.zip"
$outFull = [IO.Path]::GetFullPath($out).TrimEnd('\') + '\'
$stageFull = [IO.Path]::GetFullPath($stage)
$zipFull = [IO.Path]::GetFullPath($zip)
if (-not $stageFull.StartsWith($outFull,
      [StringComparison]::OrdinalIgnoreCase) -or
    -not $zipFull.StartsWith($outFull,
      [StringComparison]::OrdinalIgnoreCase)) {
  throw 'Refusing to clean release paths outside release-stage.'
}

if (Test-Path -LiteralPath $stage) {
  throw "Release stage already exists: $stage"
}
if (Test-Path -LiteralPath $zip) {
  throw "Release archive already exists: $zip"
}
New-Item -ItemType Directory -Path $stage -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $stage 'bios') -Force |
  Out-Null

Copy-Item -LiteralPath $launcher `
  -Destination (Join-Path $stage 'MetroidPrimeHuntersRecomp.exe')
Copy-Item -LiteralPath $runner -Destination $stage
if ($referenceRunner) {
  Copy-Item -LiteralPath $referenceRunner -Destination (Join-Path $stage 'nds_runner_lle.exe')
  Copy-Item -LiteralPath $referenceLauncher -Destination (Join-Path $stage 'Metroid Prime Hunters (Reference).exe')
  [ordered]@{
    runner_filename = 'nds_runner_lle.exe'
    runner_sha256 = (Get-FileHash -LiteralPath $referenceRunner -Algorithm SHA256).Hash.ToLowerInvariant()
    launcher_sha256 = (Get-FileHash -LiteralPath $referenceLauncher -Algorithm SHA256).Hash.ToLowerInvariant()
  } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stage 'reference-manifest.json') -Encoding UTF8
}

Copy-Item -LiteralPath $assets -Destination $stage -Recurse
Copy-Item -LiteralPath (Join-Path $root 'game.toml') -Destination $stage
Copy-Item -LiteralPath (Join-Path $root 'README.md') -Destination $stage
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $stage
# The runner links vendored melonDS, so the shipped executable is a
# GPL-3.0-or-later combined work and the release must carry the GPL text.
Copy-Item -LiteralPath (Join-Path $root 'LICENSE-GPL') -Destination $stage
# Keep notices with the binary, including licenses embedded in vendored headers.
# Read/write runtime license files so MSYS symlinks become ordinary portable text.
$licenseRoot = Join-Path $stage 'licenses'
$ndsLicenseRoot = Resolve-UnderRoot $NdsrecompRoot $root
$uiLicenseRoot = Resolve-UnderRoot $RecompUiRoot $root
$noticeFiles = [ordered]@{
  'ndsrecomp-LICENSE.txt' = Join-Path $ndsLicenseRoot 'LICENSE'
  'ndsrecomp-MIT.txt' = Join-Path $ndsLicenseRoot 'LICENSE-MIT'
  'ndsrecomp-ATTRIBUTION.md' = Join-Path $ndsLicenseRoot 'THIRD_PARTY_ATTRIBUTION.md'
  'arm-recomp-core.txt' = Join-Path $ndsLicenseRoot 'external\arm-recomp-core\LICENSE'
  'freebios.txt' = Join-Path $root 'packaging\component-notices\freebios.txt'
  'libslirp.txt' = Join-Path $ndsLicenseRoot 'runner\vendor\melonds\net\libslirp\COPYRIGHT'
  'xxhash-header.txt' = Join-Path $ndsLicenseRoot 'runner\vendor\melonds\xxhash\xxhash.h'
  'khrplatform-header.txt' = Join-Path $ndsLicenseRoot 'runner\vendor\melonds\glad\khrplatform.h'
  'recomp-ui.txt' = Join-Path $uiLicenseRoot 'LICENSE'
  'imgui.txt' = Join-Path $uiLicenseRoot 'src\third_party\imgui\LICENSE.txt'
  'fonts.md' = Join-Path $uiLicenseRoot 'assets\common\fonts\NOTICE.md'
  'images.md' = Join-Path $uiLicenseRoot 'assets\common\img\NOTICE.md'
}
New-Item -ItemType Directory -Path $licenseRoot -Force | Out-Null
foreach ($notice in $noticeFiles.GetEnumerator()) {
  [IO.File]::WriteAllBytes((Join-Path $licenseRoot $notice.Key),
    [IO.File]::ReadAllBytes($notice.Value))
}
foreach ($name in @('LatoLatin-OFL.txt', 'NotoSansSymbols2-OFL.txt',
                    'OpenMoji-LICENSE.txt')) {
  [IO.File]::WriteAllBytes((Join-Path $licenseRoot $name),
    [IO.File]::ReadAllBytes((Join-Path $root "packaging\font-notices\$name")))
}
# Keep the optional native SDK's complete dependency notice bundle with the
# Windows runner. These small repository-owned copies also package cleanly
# when building the portable Faithful configuration without an SDK checkout.
$sdkNoticeRoot = Join-Path $root 'packaging\dynarmic-notices'
$sdkNoticeDestination = Join-Path $licenseRoot 'dynarmic'
New-Item -ItemType Directory -Path $sdkNoticeDestination | Out-Null
foreach ($name in @('Boost.txt', 'Dynarmic.txt', 'fmt.txt', 'mcl.txt',
                    'robin-map.txt', 'xbyak.txt', 'Zycore.txt', 'Zydis.txt')) {
  [IO.File]::WriteAllBytes((Join-Path $sdkNoticeDestination $name),
    [IO.File]::ReadAllBytes((Join-Path $sdkNoticeRoot $name)))
}
foreach ($runtimePackage in @($SdlBackend, 'gcc-libs', 'libiconv', 'libwinpthread')) {
  $runtimeLicenses = Join-Path (Split-Path -Parent $RuntimeBinDir) "share\licenses\$runtimePackage"
  foreach ($notice in (Get-ChildItem -LiteralPath $runtimeLicenses -File -Recurse)) {
    $relative = $notice.FullName.Substring($runtimeLicenses.TrimEnd('\').Length + 1)
    $destination = Join-Path $licenseRoot "$runtimePackage\$relative"
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    [IO.File]::WriteAllBytes($destination, [IO.File]::ReadAllBytes($notice.FullName))
  }
}
Copy-Item -LiteralPath (Join-Path $root 'packaging\BIOS_README.txt') `
  -Destination (Join-Path $stage 'bios\README.txt')
Copy-Item -LiteralPath (Join-Path $root 'packaging\SOURCE_README.txt') `
  -Destination (Join-Path $stage 'SOURCE.txt')

# Audit trail: the verified bank inventory of the exact runner being shipped.
Test-MphBankInventory -Runner (Join-Path $stage 'nds_runner.exe') `
  -RepoRoot $root -ManifestPath (Join-Path $stage 'bank-manifest.txt') `
  -Quiet | Out-Null

$archiveTool = Join-Path $frameworkForPin 'tools\package_release.py'
& python $archiveTool stage-runtime --stage $stageFull --runtime-bin $RuntimeBinDir --sdl-backend SDL2 --sdl-backend SDL3
if ($LASTEXITCODE -ne 0) { throw 'Runtime dependency staging failed.' }

# ---- Self-contained live-overlay toolchain (tcc tier) ---------------------
# A player box has no gcc and no Python, so the runner's backend policy
# (runner/src/main.cpp) resolves to tcc and builds its autocompile command out
# of <exe>\overlay_toolchain\. Everything it references must be self-contained:
# the embedded CPython and the prebuilt tcc already are, and nds_recompile.exe
# needs its MinGW runtime DLLs beside it (Windows resolves an exe's imports
# from the exe's OWN directory, not the parent stage dir).
#
# Without this the shipped build still runs -- it just leaves every tier-3 page
# the prebuilt cache misses in the interpreter forever.
if (-not $SkipOverlayToolchain) {
  $ndsRoot = Resolve-UnderRoot $NdsrecompRoot $root
  $recompiler = [IO.Path]::GetFullPath(
    (Join-Path $ndsRoot (Join-Path $RecompilerBuildDir 'nds_recompile.exe')))
  if (-not (Test-Path -LiteralPath $recompiler)) {
    throw "Overlay toolchain input missing: $recompiler (build the recompiler, or pass -SkipOverlayToolchain)"
  }

  $toolchain = Join-Path $stage 'overlay_toolchain'
  New-Item -ItemType Directory -Path $toolchain -Force | Out-Null
  $dlCache = Join-Path $root 'tools\_toolchain_cache'
  New-Item -ItemType Directory -Path $dlCache -Force | Out-Null

  # Pinned by version AND content hash. An unpinned toolchain would let the
  # bytes a player compiles their game with change silently under us.
  $downloads = @(
    @{ Name = 'python-3.13.1-embed-amd64.zip'
       Uri  = 'https://www.python.org/ftp/python/3.13.1/python-3.13.1-embed-amd64.zip'
       Sha  = '7B7923FF0183A8B8FCA90F6047184B419B108CB437F75FC1C002F9D2F8BCEC16' },
    @{ Name = 'tcc-0.9.27-win64-bin.zip'
       Uri  = 'https://download.savannah.gnu.org/releases/tinycc/tcc-0.9.27-win64-bin.zip'
       Sha  = '34A721949A2583FDFF725312DA092FA0F5F1F284B702E6F811C6954714FAABB2' }
  )
  foreach ($d in $downloads) {
    $path = Join-Path $dlCache $d.Name
    if (-not (Test-Path -LiteralPath $path)) {
      Invoke-WebRequest -Uri $d.Uri -OutFile $path
    }
    $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($actual -ne $d.Sha) {
      throw "Toolchain download hash mismatch for $($d.Name): expected $($d.Sha), got $actual"
    }
  }

  Expand-Archive -LiteralPath (Join-Path $dlCache 'python-3.13.1-embed-amd64.zip') `
    -DestinationPath (Join-Path $toolchain 'python') -Force

  # The tcc zip has a single top-level tcc\ dir (tcc.exe + libtcc.dll +
  # include\ + lib\); tcc finds its own headers relative to tcc.exe, so the
  # directory ships whole rather than cherry-picked.
  $tccTmp = Join-Path $dlCache 'tcc_extract'
  if (Test-Path -LiteralPath $tccTmp) {
    Remove-Item -LiteralPath $tccTmp -Recurse -ErrorAction Stop
  }
  Expand-Archive -LiteralPath (Join-Path $dlCache 'tcc-0.9.27-win64-bin.zip') `
    -DestinationPath $tccTmp -Force
  Copy-Item -LiteralPath (Join-Path $tccTmp 'tcc') `
    -Destination (Join-Path $toolchain 'tcc') -Recurse
  Copy-Item -LiteralPath (Join-Path $root 'packaging/component-notices/TinyCC-0.9.27-COPYING.txt') `
    -Destination (Join-Path $toolchain 'tcc/COPYING')

  Copy-Item -LiteralPath $recompiler -Destination $toolchain
  foreach ($name in @('libgcc_s_seh-1.dll', 'libstdc++-6.dll',
                      'libwinpthread-1.dll')) {
    Copy-Item -LiteralPath (Join-Path $RuntimeBinDir $name) `
      -Destination $toolchain
  }
  Copy-Item -LiteralPath (Join-Path $ndsRoot 'tools\compile_live_shards.py') `
    -Destination $toolchain

  # Exactly the header closure a generated shard preprocesses: it includes
  # runtime_arm.h, which includes runtime_arm_types.h out of the shared ARM
  # core, and nothing else beyond the C library. The other headers in
  # recompiler\armv4t are relative-path shims into the submodule and would
  # break if flattened, so they are deliberately NOT staged.
  # The list lives in tools\overlay_shard_common.ps1 because the prebuilt gcc
  # cache must be BUILT against the same flattened set: compile_live_shards.py
  # hashes every *.h it is handed into the provider identity, so a header set
  # that differs by one file is a different identity and the shipped cache
  # would filter down to nothing.
  $toolInc = New-OverlayToolchainIncludeDir -NdsRoot $ndsRoot `
    -Destination (Join-Path $toolchain 'include')

  $tcMB = '{0:N1}' -f ((Get-ChildItem -LiteralPath $toolchain -Recurse -File |
    Measure-Object Length -Sum).Sum / 1MB)
  Write-Host "Bundled overlay toolchain (embedded python + tcc + recompiler): ~$tcMB MB"
}

# ---- Developer-built native shard cache -----------------------------------
# MPH generates its hottest code into RAM, so those pages cannot be compiled
# into the runner: without a cache they run in the Tier-3 interpreter until the
# player's own machine has captured and compiled them. This ships the shards a
# developer already produced by playing the benchmark routes
# (tools\build_release_shard_cache.ps1), so the covered areas are native from
# the player's first frame.
#
# Only shards whose provider identity matches THESE artifacts are staged. The
# identity folds the recompiler's REPORTED CODEGEN VERSION (not its bytes --
# see beads-yjp.52), the shard compiler's emission surface, the runtime ABI
# headers, and the backend and its flags. It is computed by importing
# ndsrecomp's own compile_live_shards.py rather than being re-derived here --
# the packager drifting from the compiler is precisely how psxrecomp shipped
# v0.11.2 with a silently empty cache.
#
# Because none of those move on a rebuild any more, a cache built for one
# release can be carried forward into the next as long as the ABI, the headers
# and the codegen versions are unchanged. v0.6.5 had to ship without one
# because the old identity hashed the whole compile script (beads-yjp.56).
#
# The staged location is not a free choice: for a shipped install the launcher
# passes --live-overlay-cache <game dir>\live-shard-cache (see
# append_live_overlay_args in launcher\recomp-ui\launcher_main.cpp), and the
# runner scans that directory recursively, keying the backend off the immediate
# parent directory name (<cache>\gcc\, <cache>\tcc\). So the subtree must be
# preserved and it must land exactly there; a flat copy, or a copy anywhere
# else, ships bytes nothing ever loads.
$shardRoot = Resolve-UnderRoot $NdsrecompRoot $root
$shardCompileScript = Join-Path $shardRoot 'tools\compile_live_shards.py'
$stagedRecompiler = Join-Path $stage 'overlay_toolchain\nds_recompile.exe'
$stagedInclude = Join-Path $stage 'overlay_toolchain\include'
if (Test-Path -LiteralPath $stagedRecompiler) {
  # The exact artifacts being shipped.
  $identityRecompiler = $stagedRecompiler
  $identityInclude = $stagedInclude
} else {
  # -SkipOverlayToolchain: nothing shipped to hash, so hash the sources the
  # shipped copies would have been made from (byte-identical either way).
  $identityRecompiler = [IO.Path]::GetFullPath(
    (Join-Path $shardRoot (Join-Path $RecompilerBuildDir 'nds_recompile.exe')))
  $identityInclude = New-OverlayToolchainIncludeDir -NdsRoot $shardRoot `
    -Destination (Join-Path ([IO.Path]::GetTempPath()) "nds_shard_inc_$PID")
}

$shardCache = ''
if ($ShardCacheDir) {
  $shardCache = if ([IO.Path]::IsPathRooted($ShardCacheDir)) {
    [IO.Path]::GetFullPath($ShardCacheDir)
  } else {
    [IO.Path]::GetFullPath((Join-Path $root $ShardCacheDir))
  }
}

if (-not $shardCache -or -not (Test-Path -LiteralPath $shardCache)) {
  if (-not $AllowNoShardCache) {
    throw @"
No prebuilt native shard cache at '$shardCache', so this package would ship
without one and every player's first visit to every area would run in the
Tier-3 interpreter.

Build one against the runner and recompiler being shipped:

  powershell -NoProfile -ExecutionPolicy Bypass -File ``
    tools\build_release_shard_cache.ps1 ``
      -RunnerBuildDir $RunnerBuildDir ``
      -NdsrecompRoot $NdsrecompRoot ``
      -RecompilerBuildDir $RecompilerBuildDir

then re-run this packager, or pass -AllowNoShardCache to ship without one.
"@
  }
  Write-Warning "No native shard cache at '$shardCache' - shipping without one because -AllowNoShardCache was given"
} else {
  $shardIdentity = Get-ShardProviderIdentity `
    -CompileScript $shardCompileScript -Recompiler $identityRecompiler `
    -IncludeDir $identityInclude -Gcc $Gcc -Python (Get-ShardPython -PythonExe $PythonExe)
  Write-Host "Release shard provider identity: $shardIdentity (only shards published under it are shipped)"

  $shards = @(Assert-ReleaseShardCacheUsable -CacheDir $shardCache `
    -Identity $shardIdentity -AllowNoShardCache:$AllowNoShardCache)
  if ($shards.Count -ne 0) {
    $shardDst = Join-Path $stage 'live-shard-cache'
    foreach ($shard in $shards) {
      $dest = Join-Path (Join-Path $shardDst $shard.Backend) $shard.Name
      New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force |
        Out-Null
      Copy-Item -LiteralPath $shard.Path -Destination $dest
    }
    $shardBytes = ($shards | Measure-Object Length -Sum).Sum
    $namespaces = @($shards | Select-Object -ExpandProperty Backend -Unique |
      Sort-Object)
    Write-Host ("Bundled native shard cache: {0} shard(s), {1:N1} MB, namespace(s) {2}" -f `
      $shards.Count, ($shardBytes / 1MB), ($namespaces -join ', '))

    # Audit trail beside bank-manifest.txt: what was shipped, and under which
    # identity, so a support report can be matched against a build.
    $manifestLines = @(
      "Metroid Prime Hunters Recomp $Version - prebuilt native shard cache",
      "",
      "provider_identity : $shardIdentity",
      "backend           : $($namespaces -join ', ')",
      "recompiler_queried: overlay_toolchain\nds_recompile.exe",
      "headers_hashed    : overlay_toolchain\include",
      "staged_at         : live-shard-cache\<backend>\",
      "shard_count       : $($shards.Count)",
      ("total_bytes       : {0}" -f $shardBytes),
      "",
      "shards:"
    )
    foreach ($shard in ($shards | Sort-Object Name)) {
      $manifestLines += ("  {0}\{1}  cpu={2} page={3} bytes={4}" -f `
        $shard.Backend, $shard.Name, $shard.Cpu, $shard.Bank, $shard.Length)
    }
    Set-Content -LiteralPath (Join-Path $stage 'shard-manifest.txt') `
      -Value $manifestLines -Encoding UTF8

    if ($ShardPerformanceGate) {
      Write-Warning '-ShardPerformanceGate is ignored by project validation policy; performance gate JSON is not required or copied.'
    }

    # Player-facing explanation, both inside the cache folder and appended to
    # the staged README so it is findable without opening the folder. Appended
    # to the STAGED copy only: the repo README is the developer document.
    $cacheReadme = Join-Path $root 'packaging\NATIVE_CACHE_README.txt'
    if (-not (Test-Path -LiteralPath $cacheReadme)) {
      throw "Player cache README missing: $cacheReadme"
    }
    Copy-Item -LiteralPath $cacheReadme `
      -Destination (Join-Path $shardDst 'README.txt')
    # Array concatenation, not @(a, b, (pipeline)): -join does not flatten a
    # nested array, it stringifies it as "System.Object[]".
    $readmeSection = @('', '## Native code cache', '') +
      @((Get-Content -LiteralPath $cacheReadme -Raw) -split "`r?`n" |
        Select-Object -Skip 3)
    Add-Content -LiteralPath (Join-Path $stage 'README.md') `
      -Value ($readmeSection -join "`n") -Encoding UTF8
  }
}

$forbidden = @(Get-ChildItem -LiteralPath $stage -File -Recurse |
  Where-Object {
    $_.Extension -in @('.nds', '.rom', '.sav', '.bin', '.gpr') -or
    $_.Name -in @('biosnds9.rom', 'biosnds7.rom', 'firmware.bin') -or
    $_.FullName -match '[\\/]generated[\\/]' -or
    $_.FullName -match 'psx\.enhancement\.(cd-speed|fast-loading)'
  })
if ($forbidden.Count -ne 0) {
  throw "Release stage contains forbidden private/derived material: $($forbidden.FullName -join ', ')"
}


# Title payload and bank/toolchain checks above remain authoritative.
$archiveTool = Join-Path $frameworkForPin 'tools\package_release.py'
$pythonImports = @()
if (-not $SkipOverlayToolchain) { $pythonImports += '--embedded-python' }
& python $archiveTool archive @pythonImports --stage $stageFull --out $zipFull --objdump (Join-Path $RuntimeBinDir 'objdump.exe')
if ($LASTEXITCODE -ne 0) { throw 'Release archive validation failed.' }

Write-Host "--- $stageName ---"
Get-ChildItem -LiteralPath $stage | Select-Object Name, Length | Out-Host
Get-FileHash -LiteralPath $zip -Algorithm SHA256 | Out-Host
