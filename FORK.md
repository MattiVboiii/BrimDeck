# BrimDeck fork (MattiVboiii)

Personal fork of [MoFeng2223/BrimDeck](https://github.com/MoFeng2223/BrimDeck). What differs from upstream on `matti` (upstream mirror is `main`).

## Behavior / product

| Delta                                                                                                       | Where                                                                |
| ----------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Quota burn-rate estimate on Usage (`~Xh · in Yh`, tooltip); Cursor cycle `Minutes` when the API omits start | `QuotaPace.cs`, `UsagePanel.cs`, `LogReader.cs`, `QuotaPaceTests.cs` |
| Agent **Done** notices re-show when the same session key is reused with the same title                      | `NoticeHub.cs`                                                       |

`src/BrimDeck/Matti/` is reserved for fork-only `.cs` files (currently empty aside from its README).

## Build / install / update

`Directory.Build.props` (root, not on upstream) sets:

- `BrimDeckRepositoryUrl` → this fork’s GitHub (updates / sensors downloads)
- `BrimDeckInstallerAppId` → distinct uninstall / update identity
- `BrimDeckDataDirSubfolder` → `BrimDeck-Matti` (separate `%LocalAppData%` data)

Also: `ForkRepositoryMetadata.targets`, `GitHubUpdates.cs` (assembly metadata), `BrimDeck.csproj` import, `installer/BrimDeck.iss` optional defines, `Publish-Release.ps1` / `Get-RepositoryBuildProperties.ps1`, `release.yml` publishes only for `MoFeng2223/BrimDeck`.

### Local update

Install a release build once, then from the repo root run `update-local.cmd` (or `scripts\Update-Local.ps1`) after you change code. It builds Release, swaps the app assemblies into the installed copy, and restarts BrimDeck. Incremental runs print per-project timings; MSBuild servers are shut down when the script finishes.

| Switch | Effect |
| ------ | ------ |
| *(none)* | Build, install, restart |
| `-NoStart` | Install only (do not restart) |
| `-Full` | Full self-contained publish into the install folder |
| `-ForceHelpers` | Rebuild `brim` / `BrimDeck.Notify` even when unchanged |

| Variable | Default / this fork |
| -------- | ------------------- |
| `BRIMDECK_INSTALL_DIR` | `%LOCALAPPDATA%\Programs\BrimDeck` |
| `BRIMDECK_DATA_DIR` | Default `%LOCALAPPDATA%\BrimDeck`; set to `%LOCALAPPDATA%\BrimDeck-Matti` for this fork’s data folder (`crash.log` on failed start) |

Settings UI still links to upstream GitHub for feedback/community.

## CI / tooling

| Item                                  | Difference                                                                  |
| ------------------------------------- | --------------------------------------------------------------------------- |
| `.github/workflows/ci.yml`            | Check suites via `scripts/Run-Checks.ps1` in parallel (incl. upstream Island/text checks) |
| `.github/workflows/upstream-sync.yml` | Syncs `main` from upstream; opens/refreshes PR `main` → `matti` when behind |
| `.gitignore`                          | Ignores `.cursor/`                                                          |
