# Installation

## Tested environment

Development and physical testing of earlier builds took place on a 13-inch MacBook Pro M1 (2020, `MacBookPro17,1`), Apple Silicon ARM64, physical Touch Bar, macOS 27.2.1 (26B131). The release-preparation build used BTT 6.1168. Neovim development used 0.12.6 with LuaJIT 2.1. Serial development used an Arduino Nano (ATmega328P), FT232R USB UART and ESP32 DevKit V1, including 9600 and 115200 baud. The owner reported stable operation during normal use on the development Mac, and a native ARM64 plugin build was verified during release preparation. The full hardware interaction checklist and independent clean installation remain pending.

## Required dependencies

1. Install BetterTouchTool in `/Applications`. Use a version that supports the physical Touch Bar and includes both `Contents/Resources/BTTSwiftPluginHeader.h` and `Contents/Frameworks/BTTPluginSupport.framework`. BTT offers a 45-day trial and requires a separate license for continued use. [BetterTouchTool installation and licensing](https://docs.folivora.ai/docs/getting-started/installation/)
2. Install the Xcode Command Line Tools if needed with `xcode-select --install`. Verify the selected developer directory with `xcode-select -p`.
3. Install a native Python 3 interpreter (3.10+) with `venv` and `ensurepip`. Set `DYNAMICBAR_PYTHON` to an executable path to select a different interpreter. pip resolves `psutil` and `pyserial` from [requirements.txt](../requirements.txt) and may download their distributions.

## Clean installation

Close any BTT editing session. From the source directory:

```sh
bash install.sh
```

The installer stages and signs the plugin with an ad-hoc signature, verifies it, and builds a fresh Python environment. It then quits BTT if running, activates the bundle in `~/Library/Application Support/BetterTouchTool/Plugins/`, verifies the installed executable, and opens BTT. The installer creates `~/.config/btt` as needed. A symlink at `~/.config/btt/venv` selects the versioned environment created for the release.

Enable Touch Bar support in BTT. Import the included `config/Dynamic Bar.bttpreset` once, or manually add the Dynamic Bar native plugin widget (`local.dynamicbar.foundation`) in Global with a fixed width of 1000 pt. Disable the macOS Control Strip if it leaves insufficient space. BTT settings and preset import are manual.

Grant BTT Accessibility access in macOS Privacy & Security for Finder focus and window actions. When prompted, approve Automation for the applications you want to control, such as Finder, iTerm2, Spotify and System Events. Denied permissions can leave the corresponding feature unavailable.

## Optional integrations

| Integration | Setup or role |
| --- | --- |
| iTerm2 and zsh | Terminal and Serial Monitor. Enable the shell hook below. |
| Spotify | Spotify.app in `/Applications`, with Automation enabled when prompted. |
| Neovim and editor plugins | Enable the bridge below. LSP diagnostics and code actions come from configured analyzers. Gitsigns, Conform, Treesitter parsers, Snacks and nvim-dap are optional. LazyVim is one way to configure these tools. |
| Homebrew | Services management. A utility can also be installed independently if it lives on a path searched by Dynamic Bar. |
| `macmon`, `brightness`, `zoxide` | Optional thermal samples, CLI display brightness fallback, and recent directories, respectively. |
| FFmpeg, Pandoc, ImageMagick, LibreOffice | Optional Finder converters. See the [format matrix](configuration.md#finder-conversion). |
| Git, project tools and editors | Git uses macOS Git. Project actions depend on installed tools such as pytest, Ruff, Cargo, CMake, npm and PlatformIO. Finder shortcuts can use VS Code or the Codex CLI. |

### zsh hook

Add this to your own `~/.zshrc` and start a new iTerm2 zsh session:

```zsh
if [[ "$TERM_PROGRAM" == "iTerm.app" && -r "$HOME/.config/btt/scripts/terminal-hooks.zsh" ]]; then
  source "$HOME/.config/btt/scripts/terminal-hooks.zsh"
fi
```

### Neovim bridge

Copy the Lua file to Neovim's `plugin` directory. Check `:echo stdpath('config')` if your setup uses a custom configuration root or `NVIM_APPNAME`. For the default path, from the source directory:

```sh
nvim_plugin="${XDG_CONFIG_HOME:-$HOME/.config}/nvim/plugin"
mkdir -p "$nvim_plugin"
cp -n scripts/dynamicbar-nvim.lua "$nvim_plugin/dynamicbar-nvim.lua"
```

An existing file is preserved by the copy command. Compare and back up that file before applying an upgrade. No `init.lua` changes are needed. Restart Neovim in the active iTerm2 session and run `:DynamicBarStatus`. Use a local TUI session. Standalone headless and unrelated editor sessions are outside the workflow.

## Upgrade and rollback

Disconnect serial devices in the panel and finish project tasks before upgrading. Keep your current BTT widget and preset. Run `bash install.sh` again. The installer preserves existing context and width settings and leaves the shell hook and editor configuration to you.

Save the printed backup path. Rollback accepts the backup for the active release and restores its prior scripts, plugin and Python environment. It preserves edited configuration. Save any changed installed scripts before rollback and restore the release copies of those scripts if the checksum check reports a change.

```sh
bash rollback.sh "/path/to/printed/backup"
```

Earlier backup formats require manual recovery. If a release operation is interrupted by a hard kill, keep the backup and staged files. Confirm the installer, rollback and uninstaller are no longer running before removing an abandoned `~/.config/btt/.dynamicbar-install-lock` directory. A legacy Python environment still needs its original base interpreter.

## Uninstallation

Run `bash uninstall.sh` from the installation source. It removes its plugin and matching installed scripts, then reopens BTT. It preserves modified or older script copies. Remove the Dynamic Bar widget or preset in BTT and your zsh hook entry if you added it. If you installed the Lua bridge, review your copy and remove only that file when desired. Config, cache, backups and Python environments are retained for inspection and manual removal.

## Untested compatibility

Intel Macs, other Mac models and other macOS releases have no verified support claim. A second-Mac clean installation, including import of the shipped preset, and the full physical interaction checklist remain to be confirmed.
