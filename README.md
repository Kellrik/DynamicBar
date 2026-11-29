# Dynamic Bar

![Dynamic Bar project banner with an illustrated interface](docs/assets/banner.svg)

A context-aware Touch Bar workspace for macOS, powered by BetterTouchTool.

![Version 0.6.0](https://img.shields.io/badge/version-v0.6.0-blue)
![Release candidate](https://img.shields.io/badge/status-release%20candidate-555)
![Apple Silicon macOS](https://img.shields.io/badge/platform-Apple%20Silicon%20macOS-333)

![Physical Touch Bar capture of the dashboard showing CPU, memory, network and thermal metrics](docs/assets/screenshots/dashboard.png)

Dynamic Bar adapts the physical Touch Bar to the foreground application and the active iTerm2 session. A Swift/AppKit plugin handles native touch gestures, with local Python workers and an optional Lua bridge for Neovim.

## Workspaces

| Workspace | What you can do |
| --- | --- |
| Dashboard | Monitor CPU, memory, network throughput and optional thermal readings. |
| Spotify | Control playback, repeat, seeking and Spotify or system volume. |
| Terminal | Navigate directories, work with Git, inspect processes, run project tasks and browse shell history. |
| USB / Serial | Connect to one local serial device, monitor text or hex, and send clipboard text after confirmation. |
| Neovim | View diagnostics, switch buffers, navigate symbols and use the interactive minimap. |
| Finder | Convert or archive files, preview batch renames, copy paths and inspect checksums. |
| System Tools | Adjust brightness and volume, choose audio devices, inspect system status and arrange windows. |

![Terminal workspace with directory, Git, process, project and tool tiles](docs/assets/screenshots/terminal-workspace.png)

![System Tools with compact brightness and volume controls and system menus](docs/assets/screenshots/system-tools.png)

[View the full Touch Bar gallery](docs/gallery.md)

## Requirements

- Apple Silicon MacBook Pro with a physical Touch Bar.
- BetterTouchTool in `/Applications`, including its bundled Swift plugin header and BTTPluginSupport framework.
- Xcode Command Line Tools and Python 3.10+ with `venv` and pip. The installer provisions `psutil` and `pyserial` in a dedicated environment.
- Accessibility and app-specific Automation permissions for the relevant controls.

iTerm2 with zsh enables Terminal and Serial Monitor. Spotify, Neovim, Homebrew and conversion tools are optional. [Dependencies and integrations](docs/installation.md#optional-integrations)

## Installation

From a checkout or extracted source directory:

```sh
bash install.sh
```

For a first installation, import `config/Dynamic Bar.bttpreset` in BetterTouchTool or add the Dynamic Bar native widget to Global at 1000 pt. Keep the existing widget when updating. [Installation, permissions, rollback and uninstallation](docs/installation.md)

## Status and limitations

v0.6.0 is an early release candidate. The development device is a 13-inch M1 MacBook Pro (2020, `MacBookPro17,1`) running macOS 27.2.1 (26B131). Other models, Intel Macs and other macOS versions are unverified. Full clean-install and physical gesture validation on a separate setup is pending.

macOS controls OLED Touch Bar dimming. Display brightness relies on private APIs or an optional fallback. Finder conversion depends on installed converters. History filtering is best-effort. [Technical notes and limitations](docs/technical-notes.md#known-limitations)

## Documentation

- [Architecture](docs/architecture.md) and [configuration](docs/configuration.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Development and contributing](CONTRIBUTING.md)
- [Changelog](CHANGELOG.md), [security](SECURITY.md) and [release checklist](docs/release-checklist.md)

## Roadmap

Possible directions include browser and embedded workspaces, serial plotting and data logging, clipboard and Codex integrations, and broader performance and compatibility testing.

## License

MIT is proposed and pending owner approval. BetterTouchTool, macOS and optional applications are distributed separately. [License proposal](LICENSE.proposed)
