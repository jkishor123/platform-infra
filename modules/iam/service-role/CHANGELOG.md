# Changelog

All notable changes to this module. Format: [Keep a Changelog](https://keepachangelog.com); versions follow ADR 0012 (a plan diff of the previous example stack
that replaces or destroys, or an interface change, is a major release). The git tag is `<area>-<name>-v<version>`; the release workflow
(`.github/workflows/release-module.yml`) refuses a version without an entry here.

## [1.0.0] - 2026-12-20

### Added
- First release: workload role under `<path_root>teams/<team>/` with a required permissions boundary, service-only trust pinned to the account, guarded inline policy statements.
