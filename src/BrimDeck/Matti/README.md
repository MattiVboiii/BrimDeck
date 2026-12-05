# Matti fork code

Put fork-specific features in this folder as new `.cs` files. They are compiled automatically with the main app (`Sdk` default globs).

Keep changes outside this folder as small as possible so merges from [MoFeng2223/BrimDeck](https://github.com/MoFeng2223/BrimDeck) `main` stay easy. Prefer settings, scripts, or new types here over editing upstream hot spots (`UsageService.cs`, `MainWindow.*`, `Core/Settings.cs`, and similar).

## Current files

_(none — folder kept for future fork-only features)_

Upstream replacements (do not reintroduce as fork copies):

- Click-through hold → upstream `App.ClickThroughHold.cs` / `HotkeyKind.HoldClickThrough`
- Device charge / expanded quota alerts → upstream notices (`DeviceNotices`, `QuotaNotices`)
- Usage trend chart → upstream `UsageTrendGraph.cs`
- Cursor Composer live badge → upstream Agents hooks / `CompactPart` notices strip (`NoticeStripAgents`)

Upstream `main` is mirrored on this fork’s `main` branch and merged into `matti` when it moves (currently synced through upstream **v1.4.0-beta.2**).
