#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================
# Dux Apps Updater
# Arch Linux | x86-64-v3
# ============================================================

REPO="Ravi-Kishor/Dux-Apps"

STATE_DIR="/var/lib/dux-apps"
STATE_FILE="$STATE_DIR/installed-tag"

# Required packages expected in every release; optional packages
# (such as dux-files-git) are installed automatically if present.
REQUIRED_PACKAGES=(
  "dux-calendar-git"
  "dux-gop-git"
  "dux-greeter"
  "dux-icons-git"
  "dux-edit-git"
)

# ============================================================
# Helpers
# ============================================================

die() {
  echo "❌ $*" >&2
  exit 1
}

require() {
  command -v "$1" >/dev/null 2>&1 ||
    die "Required command '$1' not found."
}

for CMD in \
  curl jq tar zstd sha256sum pacman install \
  mktemp grep awk sed tee sort
do
  require "$CMD"
done

# ============================================================
# Privilege escalation
# ============================================================

if command -v sudo >/dev/null 2>&1; then
  SUDO=(sudo)
elif command -v sudo-rs >/dev/null 2>&1; then
  SUDO=(sudo-rs)
else
  die "Neither sudo nor sudo-rs was found."
fi

# ============================================================
# Architecture validation
# ============================================================

[[ "$(uname -m)" == "x86_64" ]] ||
  die "Unsupported architecture: $(uname -m). Required: x86_64."

CPU_FLAGS="$(
  awk -F ': ' '/^flags[[:space:]]*:/ { print $2; exit }' /proc/cpuinfo
)"

for FLAG in avx avx2 bmi1 bmi2 f16c fma abm movbe; do
  grep -qw "$FLAG" <<<"$CPU_FLAGS" ||
    die "CPU/OS is missing required x86-64-v3 feature: $FLAG"
done

echo "✅ CPU supports x86-64-v3"

# ============================================================
# Installed release information
# ============================================================

INSTALLED_TAG="Not Installed"

if [[ -r "$STATE_FILE" ]]; then
  INSTALLED_TAG="$(<"$STATE_FILE")"
fi

echo
echo "Installed Dux Apps release: $INSTALLED_TAG"
echo "📡 Fetching latest release metadata..."

RELEASE_JSON="$(
  curl -fsSL \
    --retry 3 \
    --retry-delay 2 \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$REPO/releases/latest"
)" || die "Could not retrieve GitHub release metadata."

TAG_NAME="$(
  jq -er '.tag_name | select(type == "string" and length > 0)' \
    <<<"$RELEASE_JSON"
)" || die "Latest release has no valid tag."

echo "Latest release: $TAG_NAME"

# ============================================================
# Discover package assets dynamically
# ============================================================

mapfile -t ASSET_NAMES < <(
  jq -r '
    .assets[].name
    | select(endswith("-x86_64_v3.pkg.tar.zst"))
  ' <<<"$RELEASE_JSON" | LC_ALL=C sort
)

[[ "${#ASSET_NAMES[@]}" -gt 0 ]] ||
  die "No x86-64-v3 Arch package assets found in release $TAG_NAME."

# Ensure every required package is present in the release
for REQ_PKG in "${REQUIRED_PACKAGES[@]}"; do
  MATCH_COUNT=0
  for ASSET in "${ASSET_NAMES[@]}"; do
    if [[ "$ASSET" == "${REQ_PKG}-"* ]]; then
      ((MATCH_COUNT += 1))
    fi
  done
  [[ "$MATCH_COUNT" -eq 1 ]] ||
    die "Expected exactly one release asset for required package '$REQ_PKG' (found: $MATCH_COUNT)."
done

MANIFEST_COUNT="$(
  jq '[.assets[].name | select(. == "SHA256SUMS")] | length' \
    <<<"$RELEASE_JSON"
)"

[[ "$MANIFEST_COUNT" -eq 1 ]] ||
  die "Release must contain exactly one SHA256SUMS file."

echo
echo "Discovered release packages (${#ASSET_NAMES[@]}):"
for ASSET in "${ASSET_NAMES[@]}"; do
  echo "  • $ASSET"
done

# ============================================================
# Update selection
# ============================================================

echo
echo "Choose an action:"
echo "1) Update (skip if already installed)"
echo "2) Force install this release"

read -rp "Enter choice (1/2): " CHOICE

case "$CHOICE" in
  1)
    if [[ "$INSTALLED_TAG" == "$TAG_NAME" ]]; then
      echo "✅ Dux Apps are already up to date."
      exit 0
    fi

    PACMAN_FLAGS=(--needed)
    echo "⬆️ Updating: $INSTALLED_TAG → $TAG_NAME"
    ;;

  2)
    PACMAN_FLAGS=()
    echo "🛠️ Force installing release $TAG_NAME"
    ;;

  *)
    die "Invalid choice."
    ;;
esac

# ============================================================
# Temporary workspace
# ============================================================

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

DOWNLOAD_DIR="$TMP_DIR/downloads"
mkdir -p "$DOWNLOAD_DIR"

# ============================================================
# Download helper
# ============================================================

download_asset() {
  local asset="$1"
  local url

  url="$(
    jq -er --arg name "$asset" '
      .assets[]
      | select(.name == $name)
      | .browser_download_url
    ' <<<"$RELEASE_JSON"
  )" || die "Could not find download URL for $asset."

  echo "📥 Downloading $asset..."

  curl -fL \
    --retry 3 \
    --retry-delay 2 \
    "$url" \
    -o "$DOWNLOAD_DIR/$asset" ||
    die "Download failed: $asset"
}

# ============================================================
# Download assets
# ============================================================

download_asset "SHA256SUMS"

for ASSET in "${ASSET_NAMES[@]}"; do
  download_asset "$ASSET"
done

# ============================================================
# SHA256 verification
# ============================================================

echo
echo "🔐 Verifying SHA256 checksums..."

for ASSET in "${ASSET_NAMES[@]}"; do
  awk -v file="$ASSET" '
    {
      name = $2
      sub(/^\*/, "", name)
      if (name == file) found = 1
    }
    END { exit !found }
  ' "$DOWNLOAD_DIR/SHA256SUMS" ||
    die "SHA256SUMS is missing an entry for $ASSET."
done

(
  cd "$DOWNLOAD_DIR"
  sha256sum --check --strict SHA256SUMS
) || die "Checksum verification failed."

echo "✅ All checksums verified."

# ============================================================
# Package validation
# ============================================================

echo
echo "🔍 Validating Arch package archives..."

PACKAGE_PATHS=()
INSTALLED_PACKAGES=()

for ASSET in "${ASSET_NAMES[@]}"; do
  FILE="$DOWNLOAD_DIR/$ASSET"

  echo
  echo "Checking: $ASSET"

  # Validate Zstandard compression.
  zstd -t "$FILE" >/dev/null ||
    die "Invalid Zstandard archive: $ASSET"

  # Validate tar archive.
  tar --zstd -tf "$FILE" >/dev/null ||
    die "Invalid tar archive: $ASSET"

  # Extract .PKGINFO directly.
  PKGINFO="$(
    tar --zstd -xOf "$FILE" .PKGINFO 2>/dev/null ||
    tar --zstd -xOf "$FILE" ./.PKGINFO 2>/dev/null ||
    true
  )"

  [[ -n "$PKGINFO" ]] ||
    die "Could not extract .PKGINFO from $ASSET."

  # Read internal package name and ensure filename starts with it.
  INTERNAL_NAME="$(
    awk -F ' = ' '$1 == "pkgname" { print $2; exit }' \
      <<<"$PKGINFO"
  )"

  [[ -n "$INTERNAL_NAME" && "$ASSET" == "${INTERNAL_NAME}-"* ]] ||
    die "Package name mismatch in $ASSET (found: ${INTERNAL_NAME:-unknown})."

  # Validate architecture.
  INTERNAL_ARCH="$(
    awk -F ' = ' '$1 == "arch" { print $2; exit }' \
      <<<"$PKGINFO"
  )"

  [[ "$INTERNAL_ARCH" == "x86_64" ]] ||
    die "Invalid architecture in $ASSET: ${INTERNAL_ARCH:-unknown}."

  # Validate version.
  INTERNAL_VERSION="$(
    awk -F ' = ' '$1 == "pkgver" { print $2; exit }' \
      <<<"$PKGINFO"
  )"

  [[ -n "$INTERNAL_VERSION" ]] ||
    die "Missing package version in $ASSET."

  echo "✅ Package: $INTERNAL_NAME"
  echo "   Version: $INTERNAL_VERSION"
  echo "   Arch:    $INTERNAL_ARCH"

  PACKAGE_PATHS+=("$FILE")
  INSTALLED_PACKAGES+=("$INTERNAL_NAME")
done

# ============================================================
# Install packages
# ============================================================

echo
echo "📦 Installing all Dux Apps packages..."
echo

"${SUDO[@]}" pacman -U \
  "${PACMAN_FLAGS[@]}" \
  --noconfirm \
  "${PACKAGE_PATHS[@]}" ||
  die "Pacman installation failed. Installed release tag was not changed."

# ============================================================
# Save release state only after successful installation
# ============================================================

"${SUDO[@]}" install -d "$STATE_DIR"

printf '%s\n' "$TAG_NAME" |
  "${SUDO[@]}" tee "$STATE_FILE" >/dev/null

# ============================================================
# Final verification
# ============================================================

echo
echo "🔎 Verifying installed packages..."

"${SUDO[@]}" pacman -Q "${INSTALLED_PACKAGES[@]}" ||
  die "Could not verify all installed packages."

echo
echo "============================================================"
echo "✅ Dux Apps installation completed successfully!"
echo "============================================================"
echo
echo "Release: $TAG_NAME"
echo
echo "Installed packages:"
printf '  - %s\n' "${INSTALLED_PACKAGES[@]}"

echo
echo "Remove all installed packages with:"
echo "  sudo pacman -Rns ${INSTALLED_PACKAGES[*]}"
echo
