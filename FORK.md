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

Local deploy: `update-local.cmd` → `scripts/Update-Local.ps1`. For this fork’s data folder, set `BRIMDECK_DATA_DIR` to `%LOCALAPPDATA%\BrimDeck-Matti` (see README › Local update while developing).

Settings UI still links to upstream GitHub for feedback/community.

## CI / tooling

| Item                                  | Difference                                                                  |
| ------------------------------------- | --------------------------------------------------------------------------- |
| `.github/workflows/ci.yml`            | Check suites via `scripts/Run-Checks.ps1` in parallel (incl. upstream Island/text checks) |
| `.github/workflows/upstream-sync.yml` | Syncs `main` from upstream; opens/refreshes PR `main` → `matti` when behind |
| `.gitignore`                          | Ignores `.cursor/`                                                          |
