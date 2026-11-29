# Dynamic Bar v0.6.0 — Public Beta

## Overview

Dynamic Bar is a context-aware Touch Bar workspace for macOS, powered by BetterTouchTool. It provides native system controls, application-specific workspaces and developer tools.

## Highlights

- System Dashboard for CPU, memory, network and optional thermal metrics.
- Spotify playback controls with interactive seeking and automatic overlay dismissal.
- iTerm2 Terminal Workspace with Git, Process Monitor, Project Builder and USB / Serial Monitor.
- Neovim workspace with diagnostics, buffer and symbol navigation, and an interactive minimap.
- Finder file utilities and System Tools with native brightness and volume controls.

## Installation

Download and extract `DynamicBar-v0.6.0.zip` from the release assets or clone the repository. From the source directory, run:

```sh
bash install.sh
```

When BetterTouchTool opens, enable Touch Bar support and import `config/Dynamic Bar.bttpreset` on the first installation. Grant Accessibility and app-specific Automation permissions for the controls you use. [Detailed installation instructions](https://github.com/Kellrik/DynamicBar/blob/v0.6.0/docs/installation.md)

## Requirements

Use an Apple Silicon MacBook Pro with a physical Touch Bar, BetterTouchTool in `/Applications` with its bundled Swift plugin header and BTTPluginSupport framework, Xcode Command Line Tools, and Python 3.10+ with `venv` and pip. The installer builds the plugin locally and installs `psutil` and `pyserial`. BetterTouchTool is sold separately and requires its own license for continued use after the trial.

iTerm2 with zsh, Spotify and Neovim are optional integrations. Some Finder conversions require external utilities.

## Tested environment

Development used a 13-inch M1 MacBook Pro (2020, `MacBookPro17,1`) with a physical Touch Bar, macOS 27.2.1 (26B131) and BetterTouchTool 6.1168 during release preparation. A native ARM64 plugin build was verified, and the owner reported stable operation in normal use.

## Known limitations

This public beta has limited hardware coverage. A clean install on a separate Mac, other MacBook models, Intel Macs and other macOS versions remain unverified. Dynamic Bar relies on BetterTouchTool and uses private macOS APIs for supported display brightness controls. macOS controls Touch Bar dimming.

[Technical notes](https://github.com/Kellrik/DynamicBar/blob/v0.6.0/docs/technical-notes.md) · [Touch Bar gallery](https://github.com/Kellrik/DynamicBar/blob/v0.6.0/docs/gallery.md)

## License

MIT License. Copyright (c) 2026 Katsuhiro.
