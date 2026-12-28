# Runs the CI check suites in parallel after a Release build (or --no-build).
# Core, Media, Windows (--hosted), IslandChecks (clipboard / line / placement / font-faces / agent-icons) and panel text
# backdrops share one machine; wall time is roughly the slowest suite instead of their sum.
param(
    [switch]$NoBuild,
    # Also run every Windows check (not only the hosted subset). Informational; never fails the run.
    [switch]$AllWindows
)

$ErrorActionPreference = 'Stop'
# MSBuild otherwise keeps worker processes (dotnet MSBuild.dll /nodeReuse:true) after the build.
$env:MSBUILDDISABLENODEREUSE = '1'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

try {
    if (-not $NoBuild) {
        dotnet build BrimDeck.sln -c Release
        if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
    }

    $logRoot = Join-Path ([IO.Path]::GetTempPath()) ("BrimDeck-Checks-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $logRoot | Out-Null

    $suites = @(
        @{ Name = 'Core'; Args = @('run', '--project', 'tests/BrimDeck.Tests', '-c', 'Release', '--no-build') }
        @{ Name = 'Media'; Args = @('run', '--project', 'tests/BrimDeck.MediaTests', '-c', 'Release', '--no-build') }
        @{ Name = 'Windows'; Args = @('run', '--project', 'tests/BrimDeck.WindowsTests', '-c', 'Release', '--no-build', '--', '--hosted') }
        @{ Name = 'IslandClipboard'; Args = @('run', '--project', 'tests/BrimDeck.IslandChecks', '-c', 'Release', '-p:Platform=x64', '--no-build', '--', 'clipboard') }
        @{ Name = 'IslandLine'; Args = @('run', '--project', 'tests/BrimDeck.IslandChecks', '-c', 'Release', '-p:Platform=x64', '--no-build', '--', 'line') }
        @{ Name = 'IslandPlacement'; Args = @('run', '--project', 'tests/BrimDeck.IslandChecks', '-c', 'Release', '-p:Platform=x64', '--no-build', '--', 'placement') }
        @{ Name = 'IslandFontFaces'; Args = @('run', '--project', 'tests/BrimDeck.IslandChecks', '-c', 'Release', '-p:Platform=x64', '--no-build', '--', 'font-faces') }
        @{ Name = 'IslandAgentIcons'; Args = @('run', '--project', 'tests/BrimDeck.IslandChecks', '-c', 'Release', '-p:Platform=x64', '--no-build', '--', 'agent-icons') }
        @{ Name = 'TextBackdrops'; Args = @('run', '--project', 'scripts/readme-media', '-c', 'Release', '--', 'artifacts/text-checks', 'zh-CN', 'text-checks') }
    )

    $started = [Diagnostics.Stopwatch]::StartNew()
    $procs = foreach ($suite in $suites) {
        $out = Join-Path $logRoot "$($suite.Name).log"
        $err = Join-Path $logRoot "$($suite.Name).err"
        $process = Start-Process -FilePath dotnet -ArgumentList $suite.Args -WorkingDirectory $root `
            -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -NoNewWindow
        [pscustomobject]@{ Name = $suite.Name; Process = $process; Out = $out; Err = $err; Clock = [Diagnostics.Stopwatch]::StartNew() }
    }

    $pending = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $procs) { $pending.Add($item) }
    while ($pending.Count -gt 0) {
        foreach ($item in @($pending)) {
            if (-not $item.Process.HasExited) { continue }
            $item.Clock.Stop()
            $pending.Remove($item) | Out-Null
        }
        if ($pending.Count -gt 0) { Start-Sleep -Milliseconds 200 }
    }

    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $procs) {
        $code = $item.Process.ExitCode
        Write-Host ""
        Write-Host "===== $($item.Name) (exit $code, $([math]::Round($item.Clock.Elapsed.TotalSeconds, 1))s) ====="
        if (Test-Path -LiteralPath $item.Out) { Get-Content -LiteralPath $item.Out | Write-Host }
        if ((Test-Path -LiteralPath $item.Err) -and (Get-Item -LiteralPath $item.Err).Length -gt 0) {
            Get-Content -LiteralPath $item.Err | Write-Host
        }
        if ($code -ne 0) { $failed.Add($item.Name) }
    }

    Write-Host ""
    Write-Host "Parallel checks finished in $([math]::Round($started.Elapsed.TotalSeconds, 1))s."

    if ($AllWindows) {
        Write-Host ""
        Write-Host '===== Windows (everything, informational) ====='
        dotnet run --project tests/BrimDeck.WindowsTests -c Release --no-build
        if ($LASTEXITCODE -ne 0) { Write-Host "Windows full run exited $($LASTEXITCODE) (informational)." }
    }

    Remove-Item -LiteralPath $logRoot -Recurse -Force -ErrorAction SilentlyContinue

    if ($failed.Count -gt 0) { throw "Failed: $($failed -join ', ')" }
}
finally {
    & dotnet build-server shutdown 2>$null | Out-Null
}
