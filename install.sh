#!/usr/bin/env bash
set -euo pipefail

# SAIL CLI installer — downloads from GitHub Releases (no authentication required).
# Supports Linux (amd64) and macOS (arm64).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/standardapplied/sail/main/install.sh | bash
#   bash install.sh 0.11.2          # install specific version
#   bash install.sh v0.11.2         # also works with v prefix

readonly GITHUB_REPO="standardapplied/sail"
readonly RELEASES="https://github.com/${GITHUB_REPO}/releases/download"
readonly INSTALL_DIR="/usr/local/bin"
readonly FETCH_SECONDS=60
readonly STALL_SECONDS=15
readonly CONNECT_SECONDS=10
readonly VERSION_PATTERN='^v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
readonly BINARY="sail"

# --- Colors (disabled if not a TTY) ---
if [ -t 1 ]; then
  BOLD='\033[1m'
  GREEN='\033[0;32m'
  RED='\033[0;31m'
  RESET='\033[0m'
else
  BOLD='' GREEN='' RED='' RESET=''
fi

info()  { echo -e "${BOLD}$1${RESET}"; }
ok()    { echo -e "${GREEN}$1${RESET}"; }
fail()  { echo -e "${RED}$1${RESET}" >&2; exit 1; }

# In a UTF-8 locale bash's [0-9] also matches other scripts' digits.
is_version() { local LC_ALL=C; [[ $1 =~ $VERSION_PATTERN ]]; }

# Without -f an HTTP error is no curl error, so a 404 is refused at once, not retried.
# No --max-time: it would cut an honest slow download of the 64 MB binary.
fetch() {
  local url=$1 out=$2 missing=$3 what=$4 code
  code=$(curl -sSL --connect-timeout "$CONNECT_SECONDS" --speed-limit 1 \
    --speed-time "$STALL_SECONDS" --retry 100 --retry-all-errors --retry-max-time "$FETCH_SECONDS" \
    -w '%{http_code}' -o "$out" "$url" 2> "$WORK/curl.err") \
    || fail "Could not download $what from $url: $(tail -n 1 "$WORK/curl.err")"
  [ "$code" != 404 ] || fail "$missing"
  [ "$code" = 200 ] || fail "Could not download $what from $url: HTTP $code"
}

# --- Platform detection ---
OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
  Linux)
    PLATFORM="linux-amd64"
    [ "$ARCH" = "x86_64" ] || fail "SAIL only supports x86_64 on Linux. Detected: $ARCH"
    CHECKSUM_CMD="sha256sum"
    ELF_CHECK=true
    ;;
  Darwin)
    PLATFORM="darwin-arm64"
    CHECKSUM_CMD="shasum -a 256"
    ELF_CHECK=false
    ;;
  *)
    fail "Unsupported OS: $OS. SAIL supports Linux and macOS."
    ;;
esac

BINARY_NAME="sail-${PLATFORM}"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# --- Resolve version ---
VERSION="${1-latest}"

if [ "$VERSION" = "latest" ]; then
  info "Fetching latest version..."
  fetch "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" "$WORK/latest" \
    "$GITHUB_REPO has no release yet." "the latest version"
  VERSION=$(grep '"tag_name"' "$WORK/latest" \
    | head -1 | tr -d '", ' | sed 's/tag_name://' | sed 's/^v//')
  [ -n "$VERSION" ] || fail "Could not determine latest version from GitHub."
fi
is_version "$VERSION" || fail "Not a Sail version: \"${VERSION//[^[:alnum:].-]/?}\""

# Normalize: strip leading 'v' for display, add for URL
case "$VERSION" in
  v*) TAG="$VERSION"; VERSION="${VERSION#v}" ;;
  *)  TAG="v$VERSION" ;;
esac

info "Installing SAIL $TAG ($PLATFORM)..."

# --- Download binary ---
TMPFILE="$WORK/$BINARY"
DOWNLOAD_URL="${RELEASES}/${TAG}/${BINARY_NAME}"
info "Downloading from GitHub Releases..."
fetch "$DOWNLOAD_URL" "$TMPFILE" \
  "Release $TAG has no $BINARY_NAME. Check the version exists: $DOWNLOAD_URL" "$BINARY_NAME"

# --- Verify checksum ---
info "Verifying checksum..."
CHECKSUM_URL="${DOWNLOAD_URL}.sha256"
UNVERIFIABLE="Refusing to install an unverifiable binary."
fetch "$CHECKSUM_URL" "$WORK/checksum" \
  "Release $TAG has no checksum for $BINARY_NAME at $CHECKSUM_URL. $UNVERIFIABLE" "the checksum"
EXPECTED=$(awk 'NR == 1 { print $1; exit }' "$WORK/checksum")
printf '%s\n' "$EXPECTED" | grep -Eq '^[0-9a-f]{64}$' \
  || fail "The checksum at $CHECKSUM_URL is not a SHA-256. $UNVERIFIABLE"
ACTUAL=$($CHECKSUM_CMD "$TMPFILE" | awk '{print $1}')
if [ "$EXPECTED" != "$ACTUAL" ]; then
  fail "Checksum mismatch!\n  Expected: $EXPECTED\n  Actual:   $ACTUAL"
fi
ok "  Checksum verified."

# --- Validate binary format ---
if [ "$ELF_CHECK" = true ]; then
  ELF_MAGIC=$(head -c 4 "$TMPFILE" | od -A n -t x1 | tr -d ' \n')
  if [ "$ELF_MAGIC" != "7f454c46" ]; then
    fail "Downloaded file is not a valid Linux binary (expected ELF)."
  fi
else
  MACHO_MAGIC=$(head -c 4 "$TMPFILE" | od -A n -t x1 | tr -d ' \n')
  if [ "$MACHO_MAGIC" != "cffa edfe" ] && [ "$MACHO_MAGIC" != "cffaedfe" ]; then
    fail "Downloaded file is not a valid macOS binary (expected Mach-O)."
  fi
fi

chmod +x "$TMPFILE"

# --- Remove macOS quarantine if present ---
if [ "$OS" = "Darwin" ]; then
  xattr -d com.apple.quarantine "$TMPFILE" 2>/dev/null || true
fi

# --- Install ---
if [ -w "$INSTALL_DIR" ]; then
  mv "$TMPFILE" "$INSTALL_DIR/$BINARY"
else
  info "Installing to $INSTALL_DIR (requires sudo)..."
  sudo mv "$TMPFILE" "$INSTALL_DIR/$BINARY"
fi

# --- Verify ---
ok "Installed SAIL $TAG to $INSTALL_DIR/$BINARY"
echo

if [ "$OS" = "Darwin" ]; then
  info "Get started:"
  info "  sail client <host>  # point the CLI at your box (IP or SSH alias)"
  info "  sail spec list <project>"
else
  SUDO="sudo "
  [ "$(id -u)" -ne 0 ] || SUDO=""
  info "Get started:"
  info "  ${SUDO}sail init --as-main --handle <you>   # make this box the org's main"
  info "  ${SUDO}sail init --main <main>              # or join an existing main"
fi
