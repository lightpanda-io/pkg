#!/bin/bash
set -euo pipefail

VERSION="${LIGHTPANDA_VERSION:-latest}"
INSTALL_DIR="${LIGHTPANDA_DIR:-$HOME/.local/bin}"
BINARY_NAME="lightpanda"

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

# Download binary
echo "Downloading Lightpanda..."
curl -s --fail -L -o "$INSTALL_DIR/$BINARY_NAME" "$DOWNLOAD_URL" || exit 1

# Verify checksum
echo "Verifying checksum..."
if command -v sha256sum &> /dev/null; then
    ACTUAL_SHA256=$(sha256sum "$INSTALL_DIR/$BINARY_NAME" | awk '{print $1}')
else
    ACTUAL_SHA256=$(shasum -a 256 "$INSTALL_DIR/$BINARY_NAME" | awk '{print $1}')
fi

if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
    echo "ERROR: Checksum verification FAILED!"
    echo "  Expected: $EXPECTED_SHA256"
    echo "  Actual:   $ACTUAL_SHA256"
    rm -f "$INSTALL_DIR/$BINARY_NAME"
    exit 1
fi

echo "Checksum verified OK."
chmod a+x "$INSTALL_DIR/$BINARY_NAME"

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
echo "Manually add the directory to ~/.bashrc (or similar):"
echo "export PATH=\"$INSTALL_DIR:\$PATH\""
echo ""
echo "Run with: lightpanda serve --host 127.0.0.1 --port 9222"
