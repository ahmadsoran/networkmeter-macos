# NetworkMeter

Ultra-lightweight macOS menu bar network speed meter written in pure Swift & AppKit with zero third-party dependencies.

Shows live download and upload speeds in text directly in your macOS menu bar:

`↓ 1.2 MB/s  ↑ 340 KB/s` (green `↓` for download, red `↑` for upload)

## Features

- **Text-only menu bar display**: clean `↓` (green) and `↑` (red) speed indicators with monospaced digits (no jitter)
- **Lightweight**: native ~160 KB binary, minimal RAM/CPU overhead, no Dock icon (`LSUIElement`)
- **Accurate 64-bit counters**: reads per-interface stats via `sysctl(IFMIB_IFDATA)` without 4 GB wrap bugs or VPN double-counting
- **Interactive menu**: live session totals, per-interface breakdown, `KB/s` / `Kbps` unit toggle, refresh rate (`0.5s` / `1s` / `2s`), optional full-text coloring, and Launch at Login toggle

## One-line Install

After pushing this repository to GitHub (replace `USER/networkmeter` with your GitHub `owner/repo`):

```bash
curl -fsSL https://raw.githubusercontent.com/USER/networkmeter/main/install.sh | bash
```

Or if using a custom fork/repo:

```bash
curl -fsSL https://raw.githubusercontent.com/<owner>/<repo>/main/install.sh | NETWORKMETER_REPO=<owner>/<repo> bash
```

`install.sh` compiles `NetworkMeter.app` natively for your Mac (`arm64` or `x86_64`), installs it to `/Applications/NetworkMeter.app` (or `~/Applications`), registers a LaunchAgent for login startup, and launches it immediately.

### Local Install

```bash
git clone https://github.com/USER/networkmeter.git
cd networkmeter
./install.sh
```

## Uninstall

```bash
./uninstall.sh
```

Or via `curl`:

```bash
curl -fsSL https://raw.githubusercontent.com/USER/networkmeter/main/uninstall.sh | bash
```

## Requirements

- macOS 13.0+
- Xcode Command Line Tools (`xcode-select --install`) for `swiftc`
