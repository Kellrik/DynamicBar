# Configuration

| Setting | Location and behavior |
| --- | --- |
| Runtime root | `~/.config/btt` holds project scripts, configuration, local caches and backups. Swift invokes `venv/bin/python3` under this root. |
| Widget width | `config/bar-width.txt` under the runtime root accepts 320–1085 pt. The fallback is 1000 pt. Match the fixed width in BTT and reload the plugin after changing it. The intrinsic height is 30 pt. |
| Contexts | `config/contexts.json` accepts a `default` and `applications` mapping from bundle IDs to `dashboard`, `terminal` or `finder`. Native iTerm2 and Finder detection takes precedence. Mapping a bundle selects a view. Terminal and Finder still need their native data sources. |
| Preset | `config/Dynamic Bar.bttpreset` supplies one Global Touch Bar widget with plugin identifier `local.dynamicbar.foundation`. |
| Python | `DYNAMICBAR_PYTHON` selects the installer interpreter. The runtime follows the installed environment. |
| Optional tools | Finder and System Tools search `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin` and `/bin`. Terminal project and environment tools use the active shell's PATH. Thermal collection looks for `/opt/homebrew/bin/macmon`. |

The current refresh intervals are source constants. The UI timer ticks every 0.5 s. Finder focus checks use a 0.8 s interval and selection refresh uses 2 s. Terminal base views use 2 s, or 0.8 s with an editor snapshot. Process and project views use 1 s, and Tools and Environment use 10 s. Serial status uses 0.5 s while connected or 2 s otherwise, with a 5 s worker-response timeout. Spotify status schedules the next refresh 1.5 s after a reply. Spotify and System Tools use a 10 s idle threshold.

## Finder conversion

Batch conversion offers the intersection of available destinations for the selection. It omits the input format, including its canonical alias. Tool and codec support can vary.

| Input family | Offered outputs and tools |
| --- | --- |
| JPEG, PNG, TIFF, BMP, GIF, HEIC, WebP | JPEG, PNG, TIFF, BMP, GIF and HEIC via `sips`. WebP output and supported conversions from WebP use FFmpeg when available. PDF output uses ImageMagick. |
| PDF | PNG or JPEG via `sips` where supported. First-page conversion only. |
| MP3, WAV, FLAC, M4A, AAC, OGG, AIFF, Opus | MP3, WAV, FLAC, M4A, OGG and AAC via FFmpeg. |
| MP4, MOV, MKV, AVI, WebM, M4V | MP4, MOV, MKV, WebM and audio extraction to MP3 or WAV via FFmpeg. |
| TXT, RTF, RTFD, HTML, DOC, DOCX, ODT, WebArchive | TXT, RTF, HTML, DOCX and ODT via `textutil` where supported. TXT, HTML, DOCX, ODT and RTF can target Markdown with Pandoc. LibreOffice enables office-to-PDF conversion subject to its import support. Directory packages such as RTFD bundles are excluded by the regular-file check. |
| Markdown | HTML, DOCX, ODT, RTF or plain text with Pandoc. |

Outputs are written beside the source. Name conflicts get a numeric suffix. If another process creates a destination during publication, the operation can fail without overwriting it. A batch can leave earlier successful outputs if a later file fails.

## Project tasks

The panel finds supported manifests between the active directory and the project boundary. Python offers pytest, Ruff, package listing and `main.py` when present. Cargo offers Check, Build, Run, Test and Clippy. CMake offers Configure, Build and Test. Node exposes listed build, test and lint scripts. PlatformIO offers Build and Upload. A tool must be on the active shell PATH to expose its actions. Use project tasks only in trusted checkouts because they execute project code.
