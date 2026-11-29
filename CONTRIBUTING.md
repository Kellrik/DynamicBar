# Contributing

## Development setup

Use the source checkout and a test installation or isolated fixture. See the [installation guide](docs/installation.md) for the BTT SDK, Python and optional integrations. Keep local artifacts and exported personal presets out of changes.

## Repository structure

- `scripts/` contains the native plugin, local workers, editor bridge and shell hook.
- `config/` contains the minimal preset and configuration defaults.
- `tests/` contains mocked and filesystem-based checks.
- `docs/` describes installation, configuration and technical decisions.

## Coding conventions

Preserve native Touch Bar interactions and workspace switching. Keep optional integrations optional and give actionable errors if they are absent. Use argument arrays for external processes and retain bounded polling. Keep state local and avoid additional persistent processes where a request or existing worker suffices.

## Testing

Run `python3 -B -m unittest discover -s tests -v` and the checks in [the workflow](.github/workflows/checks.yml). Build with `sh scripts/build-plugin.sh` when the installed SDK is available. List hardware and app versions for any manual Touch Bar checks. Use disposable data and mock operations that would alter settings or hardware.

## Reporting bugs and proposing features

Use the matching issue template. Include reproduction steps, the active workspace and the exact symptom. Redact filenames, user paths, shell history, device identifiers and secrets. For a feature proposal, describe the current workflow and how it would improve. Use [the security policy](SECURITY.md) for security reports.

## Pull requests

Keep changes focused. Summarize the behavior change, tests performed and limitations. Include a real capture when changing Touch Bar rendering, using public or synthetic sample data.
