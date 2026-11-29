# Technical notes

## Shipping implementation

- **Touch tracking.** AppKit `NSButton` controls preserve native Touch Bar hit testing in BTT and support continuous drags from compact controls. The view redraws the expanded rail while tracking the gesture. The editor minimap previews locally and commits its jump at the end of the gesture.
- **Serial framing.** Swift uses POSIX `poll/read` with a five-second deadline, a 256 KiB reply cap and newline-delimited JSON. It disposes of the pipes and worker on I/O or decoding errors. Python combines pyserial port discovery with device-node scanning and closes on disconnect or stdin EOF.
- **CPU normalization.** A psutil process sample can exceed 100% in per-core units. The interface divides the summed raw samples by the logical CPU count for total-machine usage and retains access to raw per-core usage.
- **Finder.** The foreground Finder process also owns the desktop. Its focused Accessibility window determines the workspace when permission is available. An onscreen window heuristic is used otherwise.
- **Neovim.** The bridge records the server and TUI anchor, and the backend checks the live parent relationship and foreground TTY. It validates the local socket and executable before using an allowlisted RPC operation. Closing a modified buffer is refused by the bridge. Diagnostics come from Neovim and its configured tools.
- **Display brightness.** Built-in display brightness uses dynamically loaded `DisplayServicesGetBrightness` and `DisplayServicesSetBrightness`. Missing symbols and invalid results leave the optional CLI route available where applicable.
- **Polling.** Base, Directory, Git and Project use Git status. Other Terminal panels omit it. Toolchain version checks run on demand, while the Environment summary periodically checks Python. The serial worker limits automatic rescans. Swift limits concurrent operations and discards responses when the workspace or generation has changed.
- **Automatic dismissal.** The Swift view checks a 10-second idle threshold for Spotify and the System Tools overlay, including submenus and Quick Controls. It defers while tracking, dragging or waiting for an active System Tools operation. Passive refreshes do not extend idle time. Spotify ordinarily restores the previous overlay. When Spotify was opened from System Tools, idle dismissal closes both. Terminal, Finder and Neovim have no blanket idle timeout.

## Physical Touch Bar research

On the development MacBookPro17,1, standard `NSSlider` and a custom `NSView` were unreliable for the intended continuous touch interaction under BTT. In Serial Monitor testing, blocking `FileHandle.read(upToCount:)` delayed replies even when the serial devices were discoverable by macOS and pyserial. Framed polling fixed that observation in the development build.

macOS managed idle dimming of the physical OLED. Repeated BTT display or reinitialization did not reliably influence physical brightness and disrupted the interface in the v0.4.1 watchdog experiment. That experiment was abandoned.

Private framework inspection found `DFRBrightness.framework` and `CoreBrightness.framework`. Observed exports included `DFRBrightnessClientCreate`, `DFRBrightnessClientGetDimmingStep` and `DFRBrightnessClientDisplaySetDimmingStep`. Observed Objective-C classes included `BrightnessSystemClient` and `CBAutoBrightnessModuleDFR`. A read-only `ioreg -r -n backlight-dfr -l` snapshot showed `CurrentNits` of 82 and `BrightnessMilliNits` bounds of 11899 and 357099, approximately 11.9–357.1 nits. These values describe one device.

An experiment considered about 30% higher automatic brightness while preserving auto-adjustment. No separate, supported Touch Bar bias setting was confirmed, and no system settings were changed. The association between `AutoBrightnessCurve` and OLED Touch Bar control remains unverified. An external project was consulted for technical context. [Touch Bar flicker investigation](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix)

## Known limitations

- Physical OLED brightness and system idle dimming remain under macOS control. Private built-in display APIs may change.
- Finder window detection without Accessibility is approximate. App Automation and hardware audio control depend on system permissions and device support.
- PDF conversion can be limited to the first page. Long operations usually lack percentage progress. A rename can complete only part of a batch and has no full undo.
- The Terminal Tree button lists descendant processes by CPU usage in a flat view. Neovim’s summary shows error and warning counts. Its detail view can include information and hints from the bridge.
- Serial connects to one device. Plotting and CSV recording are future work.
- Terminal History filters obvious sensitive commands on a best-effort basis. Inspect entries before copying or passing them to another application.
- Neovim Debug requires nvim-dap and its development workflow had no configured debugger. Editor session association, clean setup on another Mac and physical release-candidate interactions require manual validation.
- Filesystem actions can race other processes that change the same selection. Output publication uses exclusive creation. Git follows repository hooks and remote configuration.
- Release preparation did not measure sustained CPU usage, latency or power consumption.
