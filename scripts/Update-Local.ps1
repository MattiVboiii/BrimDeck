# Builds your local BrimDeck and swaps it into the installed copy, then restarts it.
# Default: Release build, copy only BrimDeck*.dll into the installed self-contained tree; skip
# rebuilding brim/Notify when their sources are unchanged.
# -Full: replace the whole self-contained tree (first refresh, or after runtime/package changes).
# -ForceHelpers: force-rebuild brim.exe and BrimDeck.Notify.exe even when their sources look current.
param([switch]$NoStart, [switch]$Full, [switch]$ForceHelpers)
$ErrorActionPreference = 'Stop'
# MSBuild otherwise keeps worker processes (dotnet MSBuild.dll /nodeReuse:true) after the build.
$env:MSBUILDDISABLENODEREUSE = '1'
$root = Split-Path $PSScriptRoot -Parent
$install = Join-Path $env:LOCALAPPDATA 'Programs\BrimDeck'
$out = Join-Path $root '.artifacts\local-update'
$helperRoot = Join-Path $root '.artifacts\local-helpers'
$sensors = Join-Path $root 'artifacts\releases\BrimDeck.Sensors.exe'
$project = Join-Path $root 'src\BrimDeck\BrimDeck.csproj'
$cliProject = Join-Path $root 'src\BrimDeck.Cli\BrimDeck.Cli.csproj'
$notifyProject = Join-Path $root 'src\BrimDeck.Notify\BrimDeck.Notify.csproj'

function Get-CrashTail([string]$path) {
  if (-not (Test-Path $path)) { return '(no crash.log)' }
  return ((Get-Content $path -Tail 40) -join "`n")
}

function Stop-BrimDeck {
  Get-Process BrimDeck -ErrorAction SilentlyContinue | Stop-Process -Force
  $deadline = [Diagnostics.Stopwatch]::StartNew()
  while (Get-Process BrimDeck -ErrorAction SilentlyContinue) {
    if ($deadline.ElapsedMilliseconds -gt 5000) { throw 'BrimDeck did not exit after stop.' }
    Start-Sleep -Milliseconds 100
  }
}

function Get-AppAssemblies([string]$from) {
  # Managed app assemblies only (BrimDeck*.dll); host/runtime stay in the installed self-contained tree.
  Get-ChildItem $from -File -Filter 'BrimDeck*.dll' | ForEach-Object { $_.Name }
}

function Copy-AppAssemblies([string]$from, [switch]$Deps) {
  foreach ($dll in Get-AppAssemblies $from) {
    Copy-Item (Join-Path $from $dll) (Join-Path $install $dll) -Force
    $pdb = [IO.Path]::ChangeExtension($dll, '.pdb')
    $pdbSrc = Join-Path $from $pdb
    if (Test-Path $pdbSrc) { Copy-Item $pdbSrc (Join-Path $install $pdb) -Force }
  }
  # deps.json lists the app assemblies the host probes; only replace it on a full publish (FD build deps differ).
  if ($Deps) {
    $deps = 'BrimDeck.deps.json'
    $depsSrc = Join-Path $from $deps
    if (Test-Path $depsSrc) { Copy-Item $depsSrc (Join-Path $install $deps) -Force }
  }
}

function Test-InstallHasAppAssemblies([string]$from) {
  foreach ($dll in Get-AppAssemblies $from) {
    if (-not (Test-Path (Join-Path $install $dll))) { return $false }
  }
  return $true
}

function Get-TargetDir([string]$proj) {
  $dir = (& dotnet msbuild $proj -nologo -getProperty:TargetDir -p:Configuration=Release).Trim()
  if (-not $dir -or -not (Test-Path $dir)) { throw "Could not resolve TargetDir for $proj." }
  return $dir
}

# brim.exe / BrimDeck.Notify.exe must be self-contained like the release build: a framework-dependent
# apphost looks for Microsoft.NETCore.App under BrimDeck's folder and fails ("No frameworks were found").
# Publishing into a side folder and copying only the helper's own files lets them reuse the install's runtime.
function Publish-CommandHelpers {
  New-Item -ItemType Directory -Force -Path $helperRoot | Out-Null
  foreach ($item in @(
    @{ Project = $cliProject; Name = 'brim'; Out = (Join-Path $helperRoot 'cli') },
    @{ Project = $notifyProject; Name = 'BrimDeck.Notify'; Out = (Join-Path $helperRoot 'notify') }
  )) {
    Write-Host ("Publishing {0}..." -f $item.Name) -ForegroundColor Cyan
    $args = @('publish', $item.Project, '-c', 'Release', '-r', 'win-x64',
      '--self-contained', 'true', '-p:PublishSingleFile=false', '-p:PublishReadyToRun=false',
      '-o', $item.Out, '--nologo', '-v', 'q')
    & dotnet @args
    if ($LASTEXITCODE -ne 0) { throw ("{0} publish failed, installed BrimDeck left untouched." -f $item.Name) }
  }
}

function Test-HelpersNeedPublish {
  if ($ForceHelpers -or $Full) { return $true }
  $outputs = @(
    (Join-Path $helperRoot 'cli\brim.dll'),
    (Join-Path $helperRoot 'notify\BrimDeck.Notify.dll')
  )
  if ($outputs | Where-Object { -not (Test-Path $_) }) { return $true }
  $oldestOut = ($outputs | ForEach-Object { (Get-Item $_).LastWriteTimeUtc } | Measure-Object -Minimum).Minimum
  foreach ($src in @(
    (Join-Path $root 'src\BrimDeck.Cli'),
    (Join-Path $root 'src\BrimDeck.Notify'),
    (Join-Path $root 'src\BrimDeck.Protocol')
  )) {
    if (Get-ChildItem $src -Recurse -File -Include *.cs,*.csproj |
      Where-Object { $_.LastWriteTimeUtc -gt $oldestOut } |
      Select-Object -First 1) { return $true }
  }
  return $false
}

function Copy-CommandHelpers {
  # Prefer the latest helper publish folders; fall back to a full publish's $out.
  $dirs = @(
    (Join-Path $helperRoot 'cli'),
    (Join-Path $helperRoot 'notify'),
    $out
  )
  foreach ($name in @(
    'brim.exe', 'brim.dll', 'brim.deps.json', 'brim.runtimeconfig.json', 'brim.pdb',
    'BrimDeck.Notify.exe', 'BrimDeck.Notify.dll', 'BrimDeck.Notify.deps.json', 'BrimDeck.Notify.runtimeconfig.json', 'BrimDeck.Notify.pdb'
  )) {
    foreach ($dir in $dirs) {
      $src = Join-Path $dir $name
      if (Test-Path $src) { Copy-Item $src (Join-Path $install $name) -Force; break }
    }
  }
}

function Publish-AppFull {
  New-Item -ItemType Directory -Force -Path $out | Out-Null
  Write-Host 'Publishing...' -ForegroundColor Cyan
  # Local installs skip ReadyToRun: it dominates publish time and the next edit throws it away.
  $dotnetArgs = @('publish', $project, '-c', 'Release', '-r', 'win-x64',
    '--self-contained', 'true', '-p:PublishSingleFile=false', '-p:PublishReadyToRun=false',
    '-o', $out, '--nologo', '-v', 'q') + $dotnetProps
  & dotnet @dotnetArgs
  if ($LASTEXITCODE -ne 0) { throw 'Build failed, installed BrimDeck left untouched.' }
  return $out
}

if (-not (Test-Path (Join-Path $install 'BrimDeck.exe'))) { throw "BrimDeck is not installed at $install. Run the Setup once first." }

try {
  $selfContained = (Test-Path (Join-Path $install 'coreclr.dll')) -or (Test-Path (Join-Path $install 'hostfxr.dll'))
  $publishFull = $Full -or -not $selfContained

  $sw = [Diagnostics.Stopwatch]::StartNew()
  $dotnetProps = @()
  if (Test-Path $sensors) { $dotnetProps += "-p:SensorsSha256=$((Get-FileHash $sensors -Algorithm SHA256).Hash.ToLowerInvariant())" }

  $from = $null
  $copyDeps = $false
  if ($publishFull) {
    $from = Publish-AppFull
    $copyDeps = $true
  }
  else {
    Write-Host 'Building...' -ForegroundColor Cyan
    & dotnet build $project -c Release --nologo -v q @dotnetProps
    if ($LASTEXITCODE -ne 0) { throw 'Build failed, installed BrimDeck left untouched.' }
    $from = Get-TargetDir $project
    # A new BrimDeck*.dll (e.g. Protocol in 1.4) is missing from an older install: replace the whole tree once.
    if (-not (Test-InstallHasAppAssemblies $from)) {
      Write-Host 'New app assembly missing from install; doing a full swap...' -ForegroundColor Yellow
      $publishFull = $true
      $from = Publish-AppFull
      $copyDeps = $true
    }
  }

  $publishHelpers = Test-HelpersNeedPublish
  if ($publishHelpers) { Publish-CommandHelpers }
  else { Write-Host 'Helpers unchanged; skipping brim/Notify publish.' -ForegroundColor DarkGray }

  Write-Host 'Swapping in new build...' -ForegroundColor Cyan
  Stop-BrimDeck
  if ($publishFull) {
    # Full publish output may not yet include helpers; copy them into $out first when built separately.
    if ($publishHelpers -or (Test-Path (Join-Path $helperRoot 'cli\brim.exe'))) {
      foreach ($dir in @((Join-Path $helperRoot 'cli'), (Join-Path $helperRoot 'notify'))) {
        if (-not (Test-Path $dir)) { continue }
        Get-ChildItem $dir -File | ForEach-Object {
          if ($_.Name -like 'BrimDeck.Protocol.*') { return }
          if ($_.Name -like 'BrimDeck.*' -and $_.Name -notlike 'BrimDeck.Notify.*') { return }
          Copy-Item $_.FullName (Join-Path $out $_.Name) -Force
        }
      }
    }
    robocopy $out $install /E /NFL /NDL /NJH /NJS /NP /R:3 /W:1 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Copy failed (robocopy exit $LASTEXITCODE)." }
  }
  else {
    Copy-AppAssemblies $from -Deps:$copyDeps
    Copy-CommandHelpers
  }

  if (-not $NoStart) {
    $exe = Join-Path $install 'BrimDeck.exe'
    # crash.log is still under %LocalAppData%\BrimDeck (App.RecordCrashes), even when fork data uses BrimDeck-Matti.
    $crash = Join-Path $env:LOCALAPPDATA 'BrimDeck\crash.log'
    $crashBefore = if (Test-Path $crash) { (Get-Item $crash).LastWriteTimeUtc } else { [datetime]::MinValue }
    $proc = Start-Process $exe -PassThru
    Write-Host 'Checking startup...' -ForegroundColor Cyan
    $startup = [Diagnostics.Stopwatch]::StartNew()
    # Long enough to catch OnStartup faults that land after the window host starts (missing assembly, etc.).
    $stableMs = 1000
    while ($startup.ElapsedMilliseconds -lt 5000) {
      Start-Sleep -Milliseconds 100
      if ($proc.HasExited) {
        Write-Host (Get-CrashTail $crash) -ForegroundColor Red
        throw "BrimDeck exited immediately (code $($proc.ExitCode)). See crash.log above."
      }
      if (-not (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) {
        Write-Host (Get-CrashTail $crash) -ForegroundColor Red
        throw "BrimDeck failed to stay running. See crash.log above."
      }
      if ((Test-Path $crash) -and (Get-Item $crash).LastWriteTimeUtc -gt $crashBefore) {
        Write-Host (Get-CrashTail $crash) -ForegroundColor Red
        throw "BrimDeck wrote crash.log after start (UI fault). See above."
      }
      if ($startup.ElapsedMilliseconds -ge $stableMs) { break }
    }
  }
  Write-Host ("Done in {0:N0}s" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
}
finally {
  & dotnet build-server shutdown 2>$null | Out-Null
}
