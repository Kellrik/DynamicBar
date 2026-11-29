# v0.6.0 — Initial Public Release

Dynamic Bar adapts the physical Touch Bar to the active macOS app and iTerm2 session. It uses a native Swift/AppKit plugin for BetterTouchTool, with local Python workers and an optional Neovim bridge.

## Main features

- Dashboard for CPU, memory, network and optional thermal metrics.
- Spotify playback, seek, repeat and volume controls.
- iTerm2 workspaces for directories, Git, processes, project tasks, shell history and USB serial.
- Neovim diagnostics, buffer and symbol navigation, and minimap.
- Finder file operations and system controls for brightness, audio devices and windows.

## Installation

Use an Apple Silicon MacBook Pro with a physical Touch Bar, BetterTouchTool in `/Applications` with its bundled Swift plugin header and framework, Xcode Command Line Tools, and Python 3.10+ with `venv` and pip. BetterTouchTool requires a separate paid license after its trial. The installer provisions `psutil` and `pyserial`.

```sh
git clone https://github.com/Kellrik/DynamicBar.git
cd DynamicBar
bash install.sh
```

If the repository is still private, authenticate with an account that has access before cloning. On first launch, enable Touch Bar support in BetterTouchTool and import `config/Dynamic Bar.bttpreset`. Grant Accessibility and app-specific Automation permissions as needed. iTerm2 with zsh, Spotify and Neovim enable their respective workspaces.

## Tested environment and limitations

Earlier builds were exercised on a 13-inch M1 MacBook Pro (2020, `MacBookPro17,1`) running macOS 27.2.1 (26B131). Release preparation used BetterTouchTool 6.1168. Full physical validation of v0.6.0 and a clean install on a separate macOS setup are pending. Other Mac models, Intel Macs and other macOS releases remain unverified.

The installer depends on BetterTouchTool’s bundled SDK layout and uses ad-hoc code signing. Updates retain old Python environments. Uninstall retains configuration, caches, backups and environments. macOS controls Touch Bar dimming, and some features require optional converters or macOS permissions.

[Installation and dependencies](installation.md) · [Technical notes](technical-notes.md) · [Touch Bar gallery](gallery.md)
