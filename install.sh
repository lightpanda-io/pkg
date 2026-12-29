#!/bin/bash
set -euo pipefail

VERSION="${LIGHTPANDA_VERSION:-latest}"
INSTALL_DIR="${LIGHTPANDA_DIR:-$HOME/.local/bin}"
BINARY_NAME="lightpanda"

# --musl forces the musl build (Linux only). Without it, the script detects the libc
MUSL=false
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --musl)
            MUSL=true
            ;;
        -*)
            echo "ERROR: Unknown option: $arg"
            echo "Usage: install.sh [--musl] [version]"
            exit 1
            ;;
        *)
            ARGS+=("$arg")
            ;;
    esac
done
# The ${ARGS[@]+...} form avoids an "unbound variable" error on an empty array in bash 3.2 (macOS)
set -- ${ARGS[@]+"${ARGS[@]}"}

if [[ $# -gt 1 ]]; then
    echo 'ERROR: Too many arguments. Pass one version: "latest", "nightly" or a release tag (e.g. "1.0.7").'
    exit 1
fi

if [[ $# = 1 ]]; then
    VERSION=$1
fi

echo "=== Lightpanda Setup ==="
echo "Install directory: $INSTALL_DIR"

# Detect OS and architecture
OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
    Linux)
        case "$ARCH" in
            x86_64)
                ASSET_NAME="lightpanda-x86_64-linux"
                ;;
            aarch64|arm64)
                ASSET_NAME="lightpanda-aarch64-linux"
                ;;
            *)
                echo "ERROR: Unsupported architecture: $ARCH"
                exit 1
                ;;
        esac
        ;;
    Darwin)
        case "$ARCH" in
            x86_64)
                ASSET_NAME="lightpanda-x86_64-macos"
                ;;
            arm64|aarch64)
                ASSET_NAME="lightpanda-aarch64-macos"
                ;;
            *)
                echo "ERROR: Unsupported architecture: $ARCH"
                exit 1
                ;;
        esac
        ;;
    *)
        echo "ERROR: Unsupported OS: $OS"
        echo "For Windows, use WSL2 with Ubuntu and run the Linux version."
        exit 1
        ;;
esac

echo "Detected: $OS $ARCH"

if [ "$MUSL" = true ] && [ "$OS" != "Linux" ]; then
    echo "ERROR: --musl is only available on Linux."
    exit 1
fi

# Only glibc knows GNU_LIBC_VERSION: use the musl build on any other Linux, e.g. Alpine
if [ "$OS" = "Linux" ] && ! getconf GNU_LIBC_VERSION &> /dev/null; then
    MUSL=true
fi

if [ "$MUSL" = true ]; then
    echo "Using the musl build"
    ASSET_NAME="$ASSET_NAME-musl"
fi

# Check for required tools
if ! command -v curl &> /dev/null; then
    echo "ERROR: curl not found. Please install curl."
    exit 1
fi

if ! command -v jq &> /dev/null; then
    echo "ERROR: jq not found. Please install jq (needed for checksum verification)."
    exit 1
fi

if ! command -v sha256sum &> /dev/null && ! command -v shasum &> /dev/null; then
    echo "ERROR: sha256sum or shasum not found."
    exit 1
fi

# Create install directory
mkdir -p "$INSTALL_DIR"

# Fetch the release from the GitHub API: "latest" is the latest stable release
if [ "$VERSION" = "latest" ]; then
    RELEASE_NAME="the latest release"
    RELEASE_URL="https://api.github.com/repos/lightpanda-io/browser/releases/latest"
else
    RELEASE_NAME="release $VERSION"
    RELEASE_URL="https://api.github.com/repos/lightpanda-io/browser/releases/tags/$VERSION"
fi
echo "Fetching $RELEASE_NAME from the GitHub API..."
RESPONSE=$(curl -sL -w '\n%{http_code}' "$RELEASE_URL") \
    || { echo "ERROR: Could not reach the GitHub API. Check your network connection."; exit 1; }
HTTP_CODE="${RESPONSE##*$'\n'}"
RELEASE_JSON="${RESPONSE%$'\n'*}"
case "$HTTP_CODE" in
    200)
        ;;
    404)
        echo "ERROR: Could not find $RELEASE_NAME."
        echo "Pass \"latest\", \"nightly\" or a tag from https://github.com/lightpanda-io/browser/releases (e.g. \"1.0.7\")."
        exit 1
        ;;
    403|429)
        echo "ERROR: The GitHub API refused the request (HTTP $HTTP_CODE), most likely its rate limit of 60 requests per hour. Retry later."
        exit 1
        ;;
    *)
        echo "ERROR: Could not fetch $RELEASE_NAME from the GitHub API (HTTP $HTTP_CODE)."
        exit 1
        ;;
esac

VERSION=$(jq -r '.tag_name' <<< "$RELEASE_JSON" 2>/dev/null) \
    || { echo "ERROR: The GitHub API sent an unexpected response. A Wi-Fi login page or a proxy may be intercepting requests."; exit 1; }
DOWNLOAD_URL="https://github.com/lightpanda-io/browser/releases/download/$VERSION/$ASSET_NAME"
echo "Download version: $VERSION"
echo "Download URL: $DOWNLOAD_URL"

# Expected SHA256 digest of the asset
EXPECTED_DIGEST=$(jq -r --arg name "$ASSET_NAME" '.assets[] | select(.name == $name) | .digest' <<< "$RELEASE_JSON")

if [ -z "$EXPECTED_DIGEST" ] || [ "$EXPECTED_DIGEST" = "null" ]; then
    echo "ERROR: Could not retrieve checksum for $ASSET_NAME from GitHub API."
    exit 1
fi

# Strip the "sha256:" prefix
EXPECTED_SHA256="${EXPECTED_DIGEST#sha256:}"
echo "Expected SHA256: $EXPECTED_SHA256"

# Download binary to a temp file, so a failed download keeps the existing binary
TMP_FILE="$INSTALL_DIR/$BINARY_NAME.tmp"
echo "Downloading Lightpanda..."
curl -s --fail -L -o "$TMP_FILE" "$DOWNLOAD_URL" \
    || { rm -f "$TMP_FILE"; echo "ERROR: Could not download $DOWNLOAD_URL"; exit 1; }

# Verify checksum
echo "Verifying checksum..."
if command -v sha256sum &> /dev/null; then
    ACTUAL_SHA256=$(sha256sum "$TMP_FILE" | awk '{print $1}')
else
    ACTUAL_SHA256=$(shasum -a 256 "$TMP_FILE" | awk '{print $1}')
fi

if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
    echo "ERROR: Checksum verification FAILED!"
    echo "  Expected: $EXPECTED_SHA256"
    echo "  Actual:   $ACTUAL_SHA256"
    rm -f "$TMP_FILE"
    exit 1
fi

echo "Checksum verified OK."
chmod a+x "$TMP_FILE"
# Replace with mv rather than writing in place, which fails if lightpanda is running:
# macOS then kills the new binary (Killed: 9) and Linux refuses the write (Text file busy)
mv -f "$TMP_FILE" "$INSTALL_DIR/$BINARY_NAME"

# Running processes keep the old binary until they restart. Match the process name:
# a lightpanda started from the PATH has no directory in its command line
RUNNING_PIDS=$(pgrep -x "$BINARY_NAME" | paste -sd, - || true)
if [ -n "$RUNNING_PIDS" ]; then
    echo ""
    echo "WARNING: lightpanda processes are running; restart them to use the new version:"
    # BusyBox ps (Alpine) has no -p option: print only the PIDs there
    ps -o pid=,args= -p "$RUNNING_PIDS" 2> /dev/null || echo "PIDs: $RUNNING_PIDS"
fi

# Check if install directory is in PATH
if [[ ":$PATH:" != *":$INSTALL_DIR:"* ]]; then
    echo ""
    echo "WARNING: $INSTALL_DIR is not in your PATH"
    echo "Add this to your shell profile (~/.bashrc or ~/.zshrc):"
    echo "  export PATH=\"\$PATH:$INSTALL_DIR\""
fi

# Test installation
echo ""
echo "Testing Lightpanda..."
if "$INSTALL_DIR/$BINARY_NAME" version 2>/dev/null || "$INSTALL_DIR/$BINARY_NAME" --help 2>/dev/null | head -1; then
    echo "Lightpanda installed successfully!"
else
    echo "Binary installed at: $INSTALL_DIR/$BINARY_NAME"
fi

echo ""
echo "=== Setup Complete ==="
echo "Binary location: $INSTALL_DIR/$BINARY_NAME"
echo ""
echo "Run with: lightpanda serve --host 127.0.0.1 --port 9222"
