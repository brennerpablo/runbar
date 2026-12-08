<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-dark.svg">
  <img src="docs/assets/logo-light.svg" alt="Runbar" height="56">
</picture>

**Every dev server on your Mac, one click from the menu bar.**

![macOS 15+](https://img.shields.io/badge/macOS-15+-4ADE9A?style=flat-square&labelColor=151A22&logo=apple&logoColor=4ADE9A)
![Command Line Tools](https://img.shields.io/badge/builds_with-Command_Line_Tools-4ADE9A?style=flat-square&labelColor=151A22)
![Config](https://img.shields.io/badge/config-one_JSON_file-4ADE9A?style=flat-square&labelColor=151A22)
[![License: MIT](https://img.shields.io/badge/license-MIT-4ADE9A?style=flat-square&labelColor=151A22)](LICENSE)
<br>
![Swift](https://img.shields.io/badge/Swift_6-151A22?style=flat-square&logo=swift&logoColor=4ADE9A)
![SwiftUI](https://img.shields.io/badge/SwiftUI-151A22?style=flat-square&logo=swift&logoColor=4ADE9A)
![AppKit](https://img.shields.io/badge/AppKit-151A22?style=flat-square&logo=apple&logoColor=4ADE9A)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hero-dark.webp">
  <img src="docs/assets/hero-light.webp" alt="Runbar's panel: services by project with what needs you, a running service's detail, and the Disk tab">
</picture>

## Why

<table>
  <tr>
    <td align="center" width="33%"><h3>One place</h3>Next.js apps, Python APIs and docker compose stacks from every project, started and watched from the menu bar</td>
    <td align="center" width="33%"><h3>Errors that explain themselves</h3>A taken port says by whom, a crash says why, and the fix is one click away</td>
    <td align="center" width="33%"><h3>Disk back</h3>See what <code>node_modules</code>, caches, VMs, AI models, removed apps and agents' old worktrees take, and clear it all from one basket</td>
  </tr>
</table>

Runbar lists every dev server you work with, grouped by project, with the port it is **really** listening on,
its memory and CPU. Everything comes from one `config.json` that **your coding agent can write for you**, and
a `runbar` command lets you, and your agent, start, stop and read logs from the Terminal.

## Features

The panel has three tabs, each with the number that matters there: **Services** (how many run),
**Worktrees** (leftovers agents left behind) and **Disk** (what can be cleared). ⌘1, ⌘2 and ⌘3 switch
between them.

**Services**
- Start, stop and restart one service or a whole project, and **Stop all** in ⋯ stops every running service.
  Services run in a login shell, in their own process group, with their output in `~/Library/Logs/Runbar`.
- Live status, real port, memory and CPU (the process and its children), with 30 minutes of history.
- The detail view has the PID, uptime, last log, command, folder (open it in Finder, VS Code, a terminal…)
  and the live output.
- Services outlive Runbar: quitting or updating the app leaves them running, and it picks them up again
  when it opens. Optional restart on crash, health checks, and starting with Runbar (`autostart`).
- A crash says why, read from what the service printed and its folder, with the fix one click away:
  `node_modules` or a `.venv` that's gone or out of date (**Install**, **Set up**: `npm install`, `uv sync`, a
  new venv from `requirements.txt`), a venv whose Python a Homebrew upgrade took (**Rebuild**), a Prisma
  client never generated, Docker not running. The fix runs in the service's folder with its output in the
  log, and the service starts when it's done. Otherwise it says what to change: a program the login shell's
  PATH doesn't have, a script `package.json` lacks, a port that was taken.
- Each service shows what it runs (Next.js, Node, Python, Postgres, Docker…), from its `type`, a proxy's
  database or the framework in `package.json`. Brand marks from [Simple Icons](https://simpleicons.org) (CC0).
- Each project keeps its own card, with how many of its services run and one button for all of them.
  **All** and **Running** filter the list; memory and CPU of everything running sit beside them.
- Projects come in the order picked beside the filters (`settings.projectOrder`): **Running first** (the
  default; set when the panel opens, so nothing moves under the pointer), **Name**, or **Custom**. Drag a
  card by its grip, or use **Move up** and **Move down** on a right-click, and config.json takes that order.
- Runbar looks through each project's folder for dev servers config.json doesn't run yet (a `dev` script in
  `package.json`, a FastAPI, Flask or Django app, a compose file) and lists them under **services found in
  your projects**, each with a command and a free port: **Add** writes it to config.json, × stops suggesting
  it. `runbar scan` lists the same from the Terminal.
- Search stays out of the way until you press ⌘K, click the magnifier or just start typing a name or a port.
- One button beside the filters closes every project card, or opens them all (**Collapse all**, **Expand
  all**). The Disk tab has the same beside Projects and This Mac.
- Runbar lives in the menu bar, and a right-click on its icon opens the ⋯ menu. **Show in Dock** (in ⋯) puts
  it in the Dock and the app switcher too, and a click on the Dock icon opens the panel.

**Ports**
- A taken port says who holds it, with a one-click fix: stop that service, or end that process, and restart.
  Alerts gather under **Needs you** at the top of the panel, each with its fix beside it.
- An alert you won't fix goes away with its ×, **Dismiss** in the detail or **Dismiss alert** on a
  right-click: a crash counts as stopped, and something still true goes quiet until it changes.
- With `autoPort`, a service whose port is taken starts on the next free one.
- Services started outside Runbar (in Terminal, for example) are recognized by their folder.
- Ports held by other processes are listed, and the menu bar icon flags alerts.
- A port held by a LaunchAgent with `KeepAlive` says so (Kill wouldn't stick), and can be turned off or moved
  into Runbar.

**Local addresses**
- Each service with a port also answers at `http://<id>.localhost` (or the name in its `host`), whatever port
  it runs on. The browser keeps saved passwords and cookies per address, so autoPort moving a service doesn't
  lose them, and two apps stop sharing `localhost`'s cookies.
- Runbar listens on port 80 of the loopback interface, without root, and passes each request through untouched,
  WebSockets (hot reload) included. `.localhost` names reach the Mac on their own: no `/etc/hosts`.
- `{url}` and `{host}` in a command or `env` become the address (`"BETTER_AUTH_URL": "{url}"`), for apps that
  check their own URL. `http://localhost` lists every address, and a stopped service's address shows a page
  that loads the app once it's up.
- If port 80 is taken, the panel says by whom and Runbar tries again on its own; `settings.hostPort` picks
  another port, `"host": false` turns one service's address off.

**Proxies**
- Cloud SQL proxies, `kubectl port-forward` and SSH tunnels as services with `"type": "proxy"`: they open when a
  service that `needs` them starts, and close after `idle` (15 minutes by default) with no connections.
- Each proxy shows who is connected through it: a Runbar service, `psql`, TablePlus.
- An expired `gcloud` sign-in shows as such, with a button that signs in again; the proxy reopens on its own.

**Disk**
- The tab opens on the disk itself: free space, what Runbar found that can go, everything else, and when it
  was measured, with **Add all that rebuilds itself** for the caches that come back on their own.
- What each project folder holds in build output (`.next`, `.turbo`, Rust and Maven `target`…),
  dependencies (`node_modules`, `.venv`) and tool caches (`.mypy_cache`…), git worktrees included.
- **Clear**, **Reinstall** or **Delete** per folder. Reinstall runs the command picked from the lockfile
  (`npm ci`, `pnpm`, `yarn`, `bun`, `uv sync`, or a new `.venv` from `requirements.txt` with the same Python).
- Running services that use the folder are stopped first and started again when it's done.
- Only known folder names, never a symlink, never outside the project. Generic names like `build`, `dist`
  or `.cache` are never touched.

**Disk › This Mac**
- The whole Mac, sorted by what happens after you clear it: **Rebuilds itself** (dev tool and app caches,
  old logs), **Comes back** (project folders, Docker and VMs, Xcode runtimes, AI models), **Your call** (large
  files, leftovers of removed apps, the Trash) and **Needs your password** (an old macOS installer, local
  snapshots, system caches).
- Dev tools: npm, pnpm, Yarn, Bun, Homebrew, uv, pip, Poetry, CocoaPods, Playwright, Go, Cargo, SwiftPM,
  DerivedData and more, found where your login shell says they are (`$UV_CACHE_DIR`, `pnpm store path`,
  `$HF_HOME`). A tool's own command clears it when it has one (`brew cleanup`, `pnpm store prune`,
  `uv cache clean`, `xcrun simctl runtime delete`, `colima delete`).
- Apps: their caches, Chromium and Electron caches in Application Support, VS Code's without its
  WebStorage. An open app is asked to quit when the basket is cleared, and opens again after.
- AI models from Ollama, LM Studio and Hugging Face, with when each was last read; layers and files another
  model shares stay. Leftovers: folders and background updaters of apps that are gone, matched by bundle ID.
- **Nothing is deleted on the spot.** Every list, and the Projects view, adds to a **basket**: one review
  that says which apps quit, which services stop, that the password is asked once, what goes to the Trash
  and what needs an install after, with a dry run of every command. Your files are never picked for you and
  go to the Trash. Then a report: free space before and after, what comes back and when, and the installs
  to run. Every step goes to `~/Library/Logs/Runbar/cleanup.log`.
- With Full Disk Access, the Trash, Photos and app containers are measured too; without it, a line under the
  list says what stays hidden.

**Worktrees**
- The git worktrees Claude Code, Codex, Cursor and Conductor leave behind, found in your projects' repositories,
  the folders Claude Code, Codex and your editors worked in, `<repo>/.claude/worktrees`, `~/.codex/worktrees`,
  `~/.cursor/worktrees` and `~/conductor/workspaces`. Each shows its agent, branch, whether its commits are in
  `main`, when it was last used and what it takes.
- Sorted by what still ties them to a session: **Leftovers** (checked for you), **Still in a session** (used in
  the last 3 days, or a Codex chat not archived yet), **In use** (a Claude Code session, a terminal or a dev
  server works in it, with the reason in the row) and **Has your work** (**Open** takes you to it).
- One button removes what's checked and says how much it frees (**Remove 3 leftovers · 2.4 GB**).
- Changes not committed, commits on no branch, a lock, a rebase or merge under way, or checked-out submodules
  keep a worktree where it is. Everything is checked again right before it goes.
- Removing one runs `git worktree remove`, so its branch stays. Ignored files Runbar doesn't know to rebuild
  themselves (`.env`, `dist`, a local database) move to a recovery folder first, and back if git refuses;
  `node_modules`, `.next`, `.venv` and the like go with it. The recovery folder is listed in the same tab.
- Worktrees whose repository is gone go to the Trash. `runbar disk worktrees` lists the same from the Terminal.

**Coffee mode**
- The cup in the header keeps the Mac from sleeping while you're away and an agent is still working,
  **lid closed included**. Locked isn't asleep: the display still turns off and locks, and everything keeps
  running. While it's on, a strip in the panel says what it covers, with Turn off, and the `>_` in the menu
  bar turns green.
- **No lock**, in that strip, keeps the screen on and unlocked too, the way a playing video does: the display
  doesn't dim, the screen saver doesn't start and nothing locks until you lock it or close the lid. Runbar
  remembers the choice for next time.
- Not sleeping when idle needs nothing special. Not sleeping when the lid closes takes the kernel's
  `SleepDisabled` switch (`pmset -a disablesleep`), which only root can set: the first time, macOS asks for
  your password to install `/etc/sudoers.d/runbar`, which allows exactly `pmset -a disablesleep 1` and `0`.
- That switch also stops the Mac sleeping for low battery or heat, so coffee mode turns itself off at 15%
  battery or when the Mac gets critically hot, and tells you. If Runbar quits, crashes or is killed, the
  switch goes back off on its own.

## Screens

<table>
  <tr>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/conflict-dark.webp">
        <img src="docs/assets/conflict-light.webp" alt="A service that started on another port because node held its own">
      </picture>
      <b>Port conflicts</b>: who holds the port, and the fix
    </td>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/crash-dark.webp">
        <img src="docs/assets/crash-light.webp" alt="A Python API that crashed because httpx isn't installed in its .venv, with Install and start">
      </picture>
      <b>Crashes</b>: why it stopped, and the install that fixes it
    </td>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/outside-dark.webp">
        <img src="docs/assets/outside-light.webp" alt="A database started in a terminal, recognized by its folder">
      </picture>
      <b>Started elsewhere</b>: port, memory and CPU of what you ran in a terminal
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/worktrees-dark.webp">
        <img src="docs/assets/worktrees-light.webp" alt="The Worktrees tab: leftovers checked, worktrees still in a session, in use or with uncommitted work">
      </picture>
      <b>Worktrees</b>: what agents left behind, and what still has your work
    </td>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/mac-dark.webp">
        <img src="docs/assets/mac-light.webp" alt="This Mac: dev tool and app caches, Docker, Xcode and AI models, sorted by what happens after clearing them">
      </picture>
      <b>This Mac</b>: caches, VMs and models, by what comes back
    </td>
    <td width="33%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/reinstall-dark.webp">
        <img src="docs/assets/reinstall-light.webp" alt="Reinstalling node_modules: the confirmation with npm ci from package-lock.json">
      </picture>
      <b>Reinstall</b>: the exact command, before anything is deleted
    </td>
  </tr>
  <tr>
    <td colspan="3">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/agent-dark.webp">
        <img src="docs/assets/agent-light.webp" alt="The Set up with an agent window">
      </picture>
      <b>Set up with an agent</b>: one request to paste into Claude Code, Codex or Cursor
    </td>
  </tr>
</table>

> [!NOTE]
> **The screenshots use made-up projects** (Fellowship, Rivendell, Mordor, The Shire). `make screenshots`
> redraws them from that demo data in `Sources/RunbarApp/DemoShots.swift`, which only debug builds include,
> over macOS Sequoia's wallpaper when it's in `.wallpapers/` (see `scripts/screenshots.sh`).

## Configure it with your agent

Everything comes from `~/.config/runbar/config.json`. Next to it the app keeps a `schema.json` and a
`README.md` written for agents, and it reloads as soon as the file changes. **Set up with an agent…** has a
ready-made request: paste it into your agent and it scans your folders and writes the file.

```json
{
  "$schema": "./schema.json",
  "version": 1,
  "projects": {
    "fellowship": {
      "name": "Fellowship",
      "root": "~/Developer/fellowship",
      "services": {
        "gandalf-app": { "cwd": "gandalf-app", "type": "nextjs", "command": "npm run dev -- -p {port}", "port": 3000 },
        "aragorn-api": { "cwd": "aragorn-api", "type": "python", "command": ".venv/bin/uvicorn app.main:app --reload --port {port}",
                      "port": 8000, "open": "http://localhost:{port}/docs", "restart": "on-crash" },
        "boromir-db":  { "cwd": "db", "type": "docker", "command": "docker compose up", "stop": "docker compose down", "port": 5433 }
      }
    }
  }
}
```

The full format, with `env`, `envFile`, `health`, `autostart`, `autoPort`, `host` and `install`, is in
[`Sources/RunbarCore/BundledDocs.swift`](Sources/RunbarCore/BundledDocs.swift), the same text the app writes
to `~/.config/runbar/README.md`. `runbar validate` points to each error by line and column.

## Command line

```
$ runbar status
SERVICE                 STATUS          PORT    MEM       CPU     SINCE
gandalf-app             running         :3000   412 MB    3.1%    08:12
aragorn-api             running         :8000   186 MB    0.6%    08:12
legolas-worker          running         —       96 MB     0.2%    08:13
gimli-admin             stopped         :3001   —         —
elrond-app              running         :3102   356 MB    1.8%    10:03  ⚠ on :3102 · expected :3100
arwen-docs              starting        :3101   64 MB     12.0%   10:40
sauron-api              crashed         :8100   —         —         ⚠ Crashed — httpx isn't installed
                        fix: cd ~/Developer/mordor/api && .venv/bin/pip install -r requirements.txt
saruman-db              outside Runbar  :5433   220 MB    0.4%    Nov 11 18:02
frodo-site              stopped         :4321   —         —
```

<details>
<summary><b>All commands</b></summary>

| Command | What it does |
|---|---|
| `runbar validate [file] [--json]` | Checks config.json (line and column of each error) |
| `runbar scan [--all] [--json]` | Dev servers in the projects' folders that config.json doesn't run, ready to paste (`--all` includes the ignored ones) |
| `runbar disk [section] [--steps] [--json]` | What this Mac could clear, by section (caches, VMs, Xcode, models, leftovers…). Reads only; `--steps` shows what clearing would run |
| `runbar status [--json]` | Status, real port, local address, memory and CPU of each service |
| `runbar start <id> [--wait]` | Starts a service (`--wait` waits for the port to open) |
| `runbar stop <id>` | Stops the service and its child processes |
| `runbar restart <id> [--wait]` | Restarts a service |
| `runbar fix <id> [--wait]` | After a crash, runs what fixes it (`npm install`, a new `.venv`…) and starts the service |
| `runbar open <id> [--wait]` / `runbar close <id>` | Opens or closes a proxy (same as start and stop) |
| `runbar logs <id> [-n 100] [-f]` | Shows the service's output (`-f` follows it) |
| `runbar reload` | Makes the app reread config.json now |
| `runbar path` | Shows the config folder |

If the app is closed, `start`, `stop` and `restart` open it first. `--json` is there for agents.

</details>

## How it works

```mermaid
flowchart LR
  cfg["config.json<br/>written by you or your agent"]
  cli["runbar CLI"]

  subgraph app["Runbar.app · menu bar"]
    direction TB
    model["App model<br/>reads processes every 2 s<br/>6 s with the panel closed"]
    panel["Panel<br/>services · worktrees · disk"]
    model --> panel
  end

  svc["Your dev servers<br/>login shell · own process group"]

  cfg -->|"reloads on change"| app
  cli -->|"Unix socket"| app
  app -->|"start · stop · logs"| svc
  svc -.->|"libproc: tree, memory, CPU, ports, folder"| model

  style app fill:#4ADE9A,stroke:#151A22,stroke-width:2px,color:#151A22
```

<details>
<summary><b>Where things live</b></summary>

| Part | Where |
|---|---|
| JSON parser with line/column, and config validation | `Sources/RunbarCore/JSON.swift`, `Config.swift` |
| Processes: tree, memory (phys_footprint), CPU, LISTEN ports, loopback connections, folder | `Sources/RunbarCore/ProcScanner.swift` (libproc) |
| Proxies: known tools, sign-in errors, `idle`; launchd jobs behind a port | `Sources/RunbarCore/Proxy.swift`, `Launchd.swift` |
| Starting a service: login shell, its own process group, output to the log file | `Sources/RunbarCore/Spawner.swift` |
| Local addresses: the `*.localhost` proxy on port 80 and its pages | `Sources/RunbarCore/LocalHosts.swift` |
| Disk: measuring, reinstall commands, guarded deletes | `Sources/RunbarCore/DiskScanner.swift`, `Sources/RunbarApp/DiskModel.swift` |
| This Mac: what each place holds, the steps that clear it, and the checks before each delete | `Sources/RunbarCore/MacScanner.swift`, `MacDisk.swift`, `MacCleaner.swift` |
| The basket: measuring in the background, clearing (apps, one password prompt, the Trash) and the report | `Sources/RunbarApp/MacDiskModel.swift`, `MacDiskView.swift` |
| Agent worktrees: finding them, what keeps each one, removing with git and the recovery folder | `Sources/RunbarCore/Worktrees.swift`, `Sources/RunbarApp/WorktreesView.swift` |
| Unix socket between the CLI and the app | `Sources/RunbarCore/Control.swift` |
| Each service's state, re-adoption, automatic restart | `Sources/RunbarApp/ServiceRuntime.swift` |
| Crashes: why, from the output and the folder, and the command that fixes it | `Sources/RunbarCore/CrashDoctor.swift` |
| App model, monitoring every 2 s (6 s with the panel closed and nothing starting or stopping), conflict detection | `Sources/RunbarApp/AppModel.swift`, `Display.swift` |
| Menu bar icon and panel (drawn by the app, pinned under the icon) | `Sources/RunbarApp/StatusPanel.swift` |
| Coffee mode: the assertion against idle sleep, the lid switch, and the battery and heat checks | `Sources/RunbarApp/KeepAwake.swift`, `LidSleep.swift` |
| UI | `PopoverView.swift`, `ServiceDetailView.swift`, `DiskView.swift`, `AgentView.swift`, `Components.swift`, `Theme.swift` |
| App icon: drawn in SwiftUI and written as `Resources/AppIcon.icns` (`make icon`) | `scripts/app-icon.swift` |

SwiftUI's `@State` became a macro in the macOS 27 SDK and its plugin only ships with Xcode, so the views use
`@ViewState` (`Sources/RunbarApp/ViewState.swift`), which does the same with the `State` type.

</details>

## Install

**Download** [Runbar.dmg](https://github.com/brennerpablo/runbar/releases/latest/download/Runbar.dmg) (Apple silicon,
macOS 15 or newer) and drag Runbar to Applications. It isn't notarized yet, so the first time macOS blocks it: open
System Settings › Privacy & Security and click **Open Anyway**, or run
`xattr -dr com.apple.quarantine /Applications/Runbar.app`. Then **Install the runbar command** in ⋯ puts the CLI on
your PATH.

**From source**, with macOS 15 or newer and the Command Line Tools (`xcode-select --install`); no Xcode:

```bash
make install   # builds, installs to /Applications, puts `runbar` on your PATH and opens the app
```

<details>
<summary><b>Make targets</b></summary>

| Target | What it does |
|---|---|
| `make install` | Builds `Runbar.app`, installs it to `/Applications` (`~/Applications` if that isn't writable), links `runbar` and opens it. Services keep running through the restart |
| `make app` | Builds `build/Runbar.app` |
| `make run` | Builds and opens `build/Runbar.app` |
| `make dmg` | Builds `build/Runbar.dmg`, the download: the app and a link to Applications (Apple silicon, not notarized) |
| `make build` | `swift build` (debug) |
| `make screenshots` | Redraws `docs/assets/*.webp` from the demo data (needs `cwebp`: `brew install webp`) |
| `make clean` | Deletes `.build` and `build` |

`.build/debug/RunbarApp --snapshot <folder> [service-id]` draws the panel (list, detail and disk, solid and
glass, light and dark) and the agent window to PNGs with your real data, without opening the socket or
touching any service. `--snapshot-mac <folder>` measures this Mac and draws This Mac, each of its screens, the
basket and a made-up report; nothing is cleared.

To uninstall: quit Runbar, delete `Runbar.app` (in `/Applications` or `~/Applications`) and the `runbar` link (in `/opt/homebrew/bin`,
`/usr/local/bin` or `~/.local/bin`), and `sudo rm /etc/sudoers.d/runbar` if coffee mode installed it. The
configuration lives in `~/.config/runbar`, the logs in `~/Library/Logs/Runbar`.

</details>

## License

MIT. See [LICENSE](LICENSE).
