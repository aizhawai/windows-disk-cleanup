# Windows C: Drive Cleanup

A read-only scanner + risk-graded cleaner for Windows system drives. Pure PowerShell, no installation, no dependencies, no background service.

It solves the usual problem: the C: drive is full, you don't know where the space went, and you don't dare delete anything.

> Principle: **measure first, grade the risk, then delete only from an allow-list.** Anything that would need re-downloading, reinstalling, or can't be recovered is never deleted automatically.

![screenshot](docs/img/gui.png)

## Features

- **Read-only scan** (`Scan-Disk.ps1`) — measures every top-level folder, every known cleanable location, and the largest files. Writes Markdown, JSON and CSV reports. Deletes nothing.
- **Drill-down** (`Drill-Disk.ps1`) — walks a folder tree level by level until the real culprit shows up.
- **Risk grading** — every target is L1 (low risk, regenerable), L2 (medium risk, needs a decision) or L3 (personal data, never touched).
- **Checkbox GUI** (`Clean-GUI.ps1`) — tick exactly which L1 items to clean, each row showing its measured size.
- **Allow-list only** — personal folders never enter the list.
- **Full audit trail** — every run is logged with free-space before/after.

## Quick start

1. Download and extract this repository anywhere (**not** the root of C:)
2. Double-click **`3-勾选清理.bat`**
3. Wait for the measurement pass (1–2 min on first run; the component store entry walks 100k+ files and shows progress)
4. Tick the items you want → **Start cleanup (L1 only)** → confirm

Prefer to look before deleting? Double-click **`1-扫描.bat`** — it only scans and opens the report folder.

## Requirements

| | |
|---|---|
| OS | Windows 10 / 11 (Server 2016+ works too) |
| PowerShell | 5.1 (built in) or 7.x |
| Privileges | Scanning works as a normal user; cleaning `C:\Windows\Temp` needs an elevated prompt |
| Dependencies | None — no .NET SDK, no Python, no network access |

## Safety

Never touched: Desktop, Documents, Downloads, Pictures, `WinSxS`, `Installer`, `DriverStore`, `System32`, `pagefile.sys`, `hiberfil.sys`, browser passwords/cookies/bookmarks, any third-party app configuration.

Three gates on every delete: **allow-list path** + **24-hour age threshold** (temp files) + **locked files skipped** (never force-unlocked, never escalated).

L2 items are **only reported with their official commands** — the tool never executes them, because they always carry a real cost.

## Documentation

- [Standard operating procedure](docs/标准流程.md) (Chinese)
- [Risk grading and official commands](docs/风险分级.md) (Chinese)
- [How it was tested and sanitized](docs/验证与脱敏.md) (Chinese)

## License

[MIT](LICENSE)