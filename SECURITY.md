# Security policy

## Version scope

Security reports should target v0.6.0, the current release candidate. Earlier versions were internal development builds.

## Data and permissions

Dynamic Bar runs with your user privileges. Accessibility is used for Finder focus and window controls. macOS Automation grants control of specific applications when needed. The private DisplayServices API controls supported built-in display brightness and can change with macOS.

Shell and editor state, filenames, diagnostic excerpts, serial data and project output can be sensitive. Shell and editor state and job logs are processed locally. Editor snapshots include metadata and bounded excerpts. Clipboard actions can expose their content to other apps on the Mac. History filtering is best-effort. Keep caches, logs and installer backups out of reports and source control.

Spotify artwork is loaded from HTTPS. The explicit Network Test makes a TCP connection to `1.1.1.1:443`. Git, pip, build tools, converters and optional apps have their own network and security behavior. Run project actions in trusted checkouts and keep installed converters current.

## Reporting a vulnerability

A private reporting channel will be configured before public release. Use that channel once listed here. Keep sensitive reports and attachments out of public issues. Include the affected version, platform, impact and a description based on sanitized sample data.
