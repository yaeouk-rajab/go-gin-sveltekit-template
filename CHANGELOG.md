# Changelog

All notable changes to this project are documented in this file.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
versioning follows [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Tag-driven release of the backend and frontend images, with an end-to-end
  smoke test that also runs in CI.

### Security

- Updated `golang.org/x/net`, SvelteKit, `adapter-node`, Vite and vulnerable
  build-tool dependencies.
