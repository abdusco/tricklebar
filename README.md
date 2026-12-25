# TrickleBar

<p align="center">
  <img src="Assets/AppIcon.svg" alt="TrickleBar app icon" width="128" height="128">
</p>

A lightweight macOS menu bar download manager, backed by `aria2c`.

TrickleBar runs an `aria2c` daemon in the background and gives you a menu bar
popover to track active and completed downloads, plus a CLI that accepts a
subset of `aria2c`-compatible flags for easy migration.

## Screenshots

<p align="center">
  <img src="Assets/downloads.png" alt="Downloads in light mode, showing progress, speed, ETA, and downloads grouped by status" width="48%">
  <img src="Assets/add-download.png" alt="Add Download in dark mode, with a URL from the clipboard and options for the folder and filename" width="48%">
</p>

## Features

- Menu bar popover showing active and completed downloads with progress,
  speed, and ETA
- Pause / resume / cancel / retry / remove per download
- Reveal completed files in Finder
- Failed downloads show error details and logs
- Settings for download directory, max concurrent downloads, custom aria2c
  options, and the aria2c binary (with detected path and version)
- Custom URL scheme (`tricklebar://add-download?url=<encoded>`) for adding
  downloads from other apps
- CLI usable as a drop-in for common `aria2c` invocations
- Single-instance enforcement; picks a random free port per instance

## Requirements

- macOS 13.0+
- Xcode command line tools (`swiftc`)
- `aria2c` (`brew install aria2`)

## Building

```sh
./build.sh
```

This compiles `Sources/*.swift` and packages `TrickleBar.app` at the repo
root, ad-hoc code signed. Set `ARCH` to build for a specific architecture
(`arm64` or `x86_64`); defaults to the host architecture.

## Usage

Launch the menu bar app:

```sh
open TrickleBar.app
```

Add downloads from the command line (the app must already be running):

```sh
TrickleBar.app/Contents/MacOS/TrickleBar https://example.com/file.zip
```

Optionally symlink it onto your `PATH`:

```sh
sudo ln -sf "$(pwd)/TrickleBar.app/Contents/MacOS/TrickleBar" /usr/local/bin/tricklebar
```

Then:

```sh
tricklebar https://example.com/file.zip
tricklebar -d ~/Downloads -o myfile.zip https://example.com/file.zip
tricklebar -i urls.txt
tricklebar --help
```

Run `tricklebar --help` for the full list of supported flags.

The URL scheme accepts percent-encoded `url`, `dir`, `out`, `continue`, and
`on_done` query parameters. `dir`, `out`, and `continue` are passed to aria2
as per-download options, including when the app is starting or forwarding
to an existing instance. Repeat `url` to add multiple downloads with the
same options. Omitted options use the daemon defaults.

```text
tricklebar://add-download?url=https%3A%2F%2Fexample.com%2Ffile.zip&dir=%2Ftmp%2Fphotos&out=album.zip&continue=true&on_done=%2Ftmp%2Fon_done.sh
```

The executable `on_done` hook receives four arguments: status (`complete`
or `error`), downloaded file path, GID, and source URL. **Retry** reuses the
failed download's aria2 options and callback. Each attempt gets a new GID
and runs the callback once when it completes or fails.

Settings shows the detected aria2c executable and its version. Use **Choose…**
to select another executable, or **Use Default** to return to automatic discovery.
Save Changes persists the choice and restarts aria2c with the saved download session.

## Releases

Tagged pushes (`v*`) trigger a GitHub Actions workflow that builds
`arm64` and `x86_64` binaries and attaches them to a GitHub release.
