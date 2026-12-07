# Dux Apps

Dux Apps is a release automation repository for compiling and packaging upstream [Dux Labs](https://github.com/duxlabs-dev) projects into **Arch Linux `x86-64-v3` (Zen 3)** `.pkg.tar.zst` packages and publishing them as combined GitHub Releases.

This repository does not contain the core application source code. Instead, it clones the latest upstream commits, compiles each project with Zen 3 (`GOAMD64=v3`, `-march=znver3`) optimizations, builds standalone `pacman`-installable packages, and publishes them together with SHA-256 checksums.

## Packaged Applications

| Application | Package Name | Upstream Repository | Release Status |
| :--- | :--- | :--- | :--- |
| **Dux Calendar** | `dux-calendar-git` | [`duxlabs-dev/dux-calendar`](https://github.com/duxlabs-dev/dux-calendar) | Published by default |
| **Dux GOP** | `dux-gop-git` | [`duxlabs-dev/dux-gop`](https://github.com/duxlabs-dev/dux-gop) | Published by default |
| **Dux Files** | `dux-files-git` | [`duxlabs-dev/dux-files`](https://github.com/duxlabs-dev/dux-files) | Built in CI; excluded from release by default |
| **Dux Greeter** | `dux-greeter` | [`duxlabs-dev/dux-greeter`](https://github.com/duxlabs-dev/dux-greeter) | Published by default (`QTBASE=1`) |
| **Dux Icons** | `dux-icons-git` | [`duxlabs-dev/dux-icons`](https://github.com/duxlabs-dev/dux-icons) | Published by default |
| **Dux Edit** | `dux-edit-git` | [`duxlabs-dev/dux-edit`](https://github.com/duxlabs-dev/dux-edit) | Published by default |

## Build & Compilation Flags

All binaries and packages are compiled inside an Arch Linux container targeting **AMD Zen 3 / `x86-64-v3`**:

- **Go:** `GOAMD64=v3` (verified via `go version -m` on every compiled Go binary)
- **C / C++:** `-march=znver3 -mtune=znver3 -O2 -pipe -fno-plt` with CMake IPO (`CMAKE_INTERPROCEDURAL_OPTIMIZATION=ON`)
- **Linker:** `-Wl,-O2,--as-needed,-z,pack-relative-relocs`
- **Compression:** Multi-threaded ultra Zstd (`zstd -c -T0 --ultra -20 -`)
- **Dux Greeter:** Built with `QTBASE=1` for Qt Base integration

## Workflow Overview

The GitHub Actions workflow in `.github/workflows/build.yml` runs on:

- **Schedule:** Every 12 hours (`0 */12 * * *`)
- **Manual dispatch:** Via `workflow_dispatch`
- **Push:** Changes to `.github/workflows/**` on `main`

### Pipeline Steps

1. Boots an `archlinux:latest` container on `ubuntu-latest` and installs Go, CMake, Ninja, `ccache`, `base-devel`, and required Qt6/Wayland dependencies.
2. Resolves upstream `HEAD` commit hashes to key the Go module, Go build, and `ccache` caches.
3. Clones all six upstream repositories in parallel with full commit history (`0.0.0.r<count>.g<short_sha>` versioning).
4. Compiles and stages each project under `/usr` alongside its `LICENSE` and `README.md`.
5. Verifies `GOAMD64=v3` metadata in every Go executable.
6. Builds standalone `.pkg.tar.zst` packages via `makepkg` and generates `SHA256SUMS`.
7. Publishes a combined GitHub Release tagged `dux-apps-<run_number>-<short_sha>`.

## Installation

Download the `.pkg.tar.zst` archives and `SHA256SUMS` from the [latest release](https://github.com/Ravi-Kishor/Dux-Apps/releases/latest), verify checksums, and install with `pacman`:

```bash
sha256sum -c SHA256SUMS
sudo pacman -U ./*.pkg.tar.zst
