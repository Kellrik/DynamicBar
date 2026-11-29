# Architecture

```mermaid
flowchart TD
    BTT[BetterTouchTool] --> UI[Dynamic Bar Swift and AppKit plugin]
    UI --> Mac[macOS APIs]
    UI --> Metrics[metrics.py sampler]
    UI --> Backend[terminal.py subprocesses]
    UI --> Spotify[spotify.applescript]
    UI <-->|JSON lines over pipes| Serial[terminal.py serial worker]
    Backend --> Finder[Finder JavaScript for Automation]
    Backend -->|Active iTerm2 TTY| Terminal[iTerm2 AppleScript]
    Hooks[Optional zsh hooks] -->|Per-TTY state| Backend
    Bridge[Optional Neovim Lua bridge] -->|JSON snapshot| Backend
    Backend -->|Local Unix socket RPC| Bridge
```

| Source | Responsibility |
| --- | --- |
| `scripts/DynamicBar.swift` | AppKit view, native buttons, touch tracking, panel state, context dispatch, CoreAudio, display APIs and backend orchestration. |
| `scripts/metrics.py` | One-second CPU, memory and network samples with optional `macmon` thermal data. A lock prevents duplicate collectors writing the same file. |
| `scripts/terminal.py` | Terminal, Git, project jobs, Neovim client, Finder, System Tools and Serial Monitor. |
| `scripts/terminal-hooks.zsh` | Publishes one local state file per tty. Includes the working directory, shell PID, executable token, timing, exit status, active environment and PATH. |
| `scripts/dynamicbar-nvim.lua` | Debounced editor metadata snapshots and an allowlisted editor action dispatcher. |
| `scripts/spotify.applescript` | Playback state and commands through Spotify's Apple Events dictionary. |
| `scripts/build-plugin.sh` | Compiles with the BTT SDK header and framework from the installed app, links and ad-hoc signs a bundle. |
| `config/` | Minimal global BTT preset and default width and context files. |

## Context and interaction

Swift observes foreground applications. iTerm2 selects Terminal, where the active TTY determines whether the editor UI is available. Finder uses the focused window's Accessibility role and minimized status. Without AX access, ordinary onscreen Finder windows provide a fallback heuristic. The default desktop view is Dashboard. Overlays and native tracking state live in Swift. The system scheduler checks dismissal on the existing view timer.

Terminal requests resolve the current iTerm2 TTY instead of selecting an arbitrary shell. The backend checks the corresponding zsh PID's tty and working directory. Git actions also re-resolve the root and require an idle shell for mutations. Process controls recheck session, descendants and creation times. Directory and History send text to the validated iTerm2 session without Return. Finder's Open Here intentionally runs a quoted command in a **new** iTerm2 window.

## Local editor and serial IPC

The Lua bridge publishes basename and editor metadata, bounded diagnostic messages and symbol names, and register names without values. It avoids copying full buffers. Python validates the PID and foreground TTY, accounts for a Neovim server under its TUI parent, and checks that the expected socket is a Unix socket owned by the current user. Before RPC it checks the recorded executable against the live process. RPC checks the current buffer again. There is no TCP listener. Stale metadata may remain after an abnormal editor exit.

Serial uses one persistent Python worker for the BTT process, with one open connection. Swift sends JSON lines on stdin and reads complete replies on stdout using bounded POSIX `poll/read`. Python monitors USB disconnect and closes on pipe EOF. Swift closes pipes and terminates an unresponsive worker before the next request. The worker reports read/write errors and keeps a bounded receive buffer.

## Scheduling, caches and errors

Swift dispatches subprocess work off the drawing thread and merges results on the main thread. Pending flags throttle concurrent work and context or generation checks reject stale replies. Project jobs run separately from interactive terminal sessions. They keep local job status and logs under the terminal cache. Metrics samples, per-TTY state, editor snapshots, local sockets and seek diagnostics are under `~/.config/btt/cache`. The local file permissions and session checks reduce accidental cross-session actions. The same user can inspect or alter their own files and run their own tools.

Child processes use explicit argument arrays and timeouts for individual commands. Long-running project jobs can be cancelled. UI confirmations guard selected mutations. Conversion and archive output uses staging and exclusive publication. Network Test opens a TCP connection to `1.1.1.1:443`. Spotify loads artwork from HTTPS URLs supplied by the player. Git remotes, pip and optional tools use their own networking rules. [Security policy](../SECURITY.md)
