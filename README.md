# Dynamic Bar

![Dynamic Bar project banner with an illustrated interface](docs/assets/banner.svg)

A context-aware Touch Bar workspace for macOS, powered by BetterTouchTool.

![Version 0.6.0](https://img.shields.io/badge/version-v0.6.0-blue)
[![Public Beta](https://img.shields.io/badge/status-public%20beta-555)](https://github.com/Kellrik/DynamicBar/releases/tag/v0.6.0)
![Apple Silicon macOS](https://img.shields.io/badge/platform-Apple%20Silicon%20macOS-333)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Source checks](https://github.com/Kellrik/DynamicBar/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/Kellrik/DynamicBar/actions/workflows/checks.yml)

![Physical Touch Bar capture of the dashboard showing CPU, memory, network and thermal metrics](docs/assets/screenshots/dashboard.png)

Dynamic Bar adapts the physical Touch Bar to the foreground application and the active iTerm2 session. A Swift/AppKit plugin handles native touch gestures, with local Python workers and an optional Lua bridge for Neovim.

## Workspaces

| Workspace | What you can do |
| --- | --- |
| [Dashboard](docs/gallery.md#dashboard-and-monitoring) | Monitor CPU, memory, network throughput and optional thermal readings. |
| [Spotify](docs/gallery.md#spotify) | Control playback, repeat, seeking and Spotify or system volume. |
| [Terminal](docs/gallery.md#terminal) | Navigate directories, work with Git, inspect processes, run project tasks and browse shell history. |
| [USB / Serial](docs/gallery.md#usb--serial) | Connect to one local serial device, monitor text or hex, and send clipboard text after confirmation. |
| [Neovim](docs/gallery.md#neovim) | View diagnostics, switch buffers, navigate symbols and use the interactive minimap. |
| [Finder](docs/gallery.md#finder) | Convert or archive files, preview batch renames, copy paths and inspect checksums. |
| [System Tools](docs/gallery.md#system-tools) | Adjust brightness and volume, choose audio devices, inspect system status and arrange windows. |

![Terminal workspace with directory, Git, process, project and tool tiles](docs/assets/screenshots/terminal-workspace.png)

![System Tools with compact brightness and volume controls and system menus](docs/assets/screenshots/system-tools.png)

[View the full Touch Bar gallery](docs/gallery.md)

## Requirements

- Apple Silicon MacBook Pro with a physical Touch Bar.
- BetterTouchTool in `/Applications`, including its bundled Swift plugin header and BTTPluginSupport framework. BetterTouchTool is a separate paid application with a trial period. Dynamic Bar does not include a BetterTouchTool license.
- Xcode Command Line Tools and Python 3.10+ with `venv` and pip. The installer provisions `psutil` and `pyserial` in a dedicated environment.
- Accessibility and app-specific Automation permissions for the relevant controls.

iTerm2 with zsh enables Terminal and Serial Monitor. Spotify, Neovim, Homebrew and conversion tools are optional. [Dependencies and integrations](docs/installation.md#optional-integrations)

## Installation

Download and extract the source archive from the [v0.6.0 release](https://github.com/Kellrik/DynamicBar/releases/tag/v0.6.0) and run `bash install.sh` inside it, or clone the repository:

```sh
git clone https://github.com/Kellrik/DynamicBar.git
cd DynamicBar
bash install.sh
```

After BetterTouchTool opens on the first installation, import the minimal preset at `config/Dynamic Bar.bttpreset`. Keep the existing widget when updating. [Installation, permissions, rollback and uninstallation](docs/installation.md)

## Status and limitations

v0.6.0 is a public beta. The development device is a 13-inch M1 MacBook Pro (2020, `MacBookPro17,1`) running macOS 27.2.1 (26B131), with BetterTouchTool 6.1168. The owner reported stable Touch Bar operation during normal use, and a native ARM64 build was verified during release preparation. A clean installation on a separate Mac, other Mac models, Intel Macs and other macOS versions remain unverified.

macOS controls OLED Touch Bar dimming. Display brightness relies on private APIs or an optional fallback. Finder conversion depends on installed converters. History filtering is best-effort. [Technical notes and limitations](docs/technical-notes.md#known-limitations)

## Documentation

- [Architecture](docs/architecture.md) and [configuration](docs/configuration.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Development and contributing](CONTRIBUTING.md)
- [Changelog](CHANGELOG.md), [security](SECURITY.md) and [release checklist](docs/release-checklist.md)

## Roadmap

Possible directions include browser and embedded workspaces, serial plotting and data logging, clipboard and Codex integrations, and broader performance and compatibility testing.

## License

Dynamic Bar’s own code is released under the MIT License. BetterTouchTool, macOS, third-party applications and dependencies retain their own licenses. [MIT License](LICENSE)
