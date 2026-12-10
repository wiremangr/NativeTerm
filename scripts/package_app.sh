#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="NativeTerm"
BUILD_DIR="$ROOT/.build/release"
APP_DIR="$ROOT/build/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
DEPS_DIR="$ROOT/.deps"
SWIFTTERM_DIR="$DEPS_DIR/SwiftTerm"
# Pinned SwiftTerm revision for reproducible builds (avoid floating main).
SWIFTTERM_REF="${SWIFTTERM_REF:-2b534ab8baa1b692f53e820cfebf05f1acaa5085}"

mkdir -p "$ROOT/build"

package_bundle() {
  local bin="$1"
  local dylib="${2:-}"
  echo "==> Packaging ${APP_NAME}.app..."
  rm -rf "$APP_DIR"
  mkdir -p "$MACOS" "$RESOURCES"
  cp "$bin" "$MACOS/$APP_NAME"
  chmod +x "$MACOS/$APP_NAME"
  if [[ -n "$dylib" && -f "$dylib" ]]; then
    cp "$dylib" "$MACOS/libSwiftTerm.dylib"
    install_name_tool -id @executable_path/libSwiftTerm.dylib "$MACOS/libSwiftTerm.dylib" 2>/dev/null || true
    install_name_tool -change "$dylib" @executable_path/libSwiftTerm.dylib "$MACOS/$APP_NAME" 2>/dev/null || true
    install_name_tool -change /tmp/libSwiftTerm.dylib @executable_path/libSwiftTerm.dylib "$MACOS/$APP_NAME" 2>/dev/null || true
    # also fix any @rpath reference
    install_name_tool -change @rpath/libSwiftTerm.dylib @executable_path/libSwiftTerm.dylib "$MACOS/$APP_NAME" 2>/dev/null || true
  fi

  cat > "$CONTENTS/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>NativeTerm</string>
    <key>CFBundleDisplayName</key>
    <string>NativeTerm</string>
    <key>CFBundleIdentifier</key>
    <string>dev.local.NativeTerm</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.2</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>NativeTerm</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>NativeTerm uses the local network to connect to remote hosts via SSH and SFTP.</string>
</dict>
</plist>
PLIST

  echo "==> Ad-hoc signing ${APP_NAME}.app..."
  codesign --force --deep --sign - "$APP_DIR"

  echo "==> Verifying code signature..."
  codesign --verify --deep --strict --verbose=2 "$APP_DIR"

  echo "==> Code signing successful."
  echo "==> Done: $APP_DIR"
  echo "Run with: open \"$APP_DIR\""
}

prepare_swiftterm() {
  local PATCH_FILE="$ROOT/patches/swiftterm-native-term.patch"
  if [[ ! -f "$PATCH_FILE" ]]; then
    echo "==> ERROR: SwiftTerm patch not found: $PATCH_FILE" >&2
    exit 1
  fi

  if [[ ! -d "$SWIFTTERM_DIR/.git" ]]; then
    echo "==> Fetching SwiftTerm (${SWIFTTERM_REF})..."
    mkdir -p "$DEPS_DIR"
    rm -rf "$SWIFTTERM_DIR"
    mkdir -p "$SWIFTTERM_DIR"
    git -C "$SWIFTTERM_DIR" init -q
    git -C "$SWIFTTERM_DIR" remote add origin https://github.com/migueldeicaza/SwiftTerm.git
    git -C "$SWIFTTERM_DIR" fetch --depth 1 origin "$SWIFTTERM_REF"
    git -C "$SWIFTTERM_DIR" checkout --quiet FETCH_HEAD
  else
    echo "==> Using cached SwiftTerm at $SWIFTTERM_DIR (expected ref: $SWIFTTERM_REF)"
    # Ensure the pinned revision is present/checked out.
    if ! git -C "$SWIFTTERM_DIR" rev-parse --verify --quiet "${SWIFTTERM_REF}^{commit}" >/dev/null; then
      git -C "$SWIFTTERM_DIR" fetch --depth 1 origin "$SWIFTTERM_REF"
    fi
    # Reset to a clean pinned revision before applying the local patch.
    git -C "$SWIFTTERM_DIR" checkout --quiet "$SWIFTTERM_REF" 2>/dev/null || git -C "$SWIFTTERM_DIR" checkout --quiet FETCH_HEAD
    git -C "$SWIFTTERM_DIR" reset --hard --quiet "$SWIFTTERM_REF"
    git -C "$SWIFTTERM_DIR" clean -fdq
  fi

  echo "==> Applying SwiftTerm patch ($PATCH_FILE)..."
  if git -C "$SWIFTTERM_DIR" apply --reverse --check "$PATCH_FILE" >/dev/null 2>&1; then
    echo "==> SwiftTerm patch already applied."
  else
    git -C "$SWIFTTERM_DIR" apply --check "$PATCH_FILE"
    git -C "$SWIFTTERM_DIR" apply "$PATCH_FILE"
    echo "==> SwiftTerm patch applied."
  fi

  # Verify the patched API is present before any build path starts.
  if ! grep -q "LocalProcessTerminalOutputObserver" "$SWIFTTERM_DIR/Sources/SwiftTerm/Mac/MacLocalTerminalView.swift"; then
    echo "==> ERROR: SwiftTerm patch verification failed (observer API not found)." >&2
    exit 1
  fi
  echo "==> SwiftTerm patch verified."
}

build_with_swiftpm() {
  echo "==> Building with SwiftPM..."
  swift build -c release 2>"$ROOT/build/swiftpm-build.log"
}

build_manual() {
  echo "==> SwiftPM unavailable on this system, using direct swiftc build..."
  local SDK
  SDK="$(xcrun --show-sdk-path)"

  local STUB="$DEPS_DIR/SwiftTermBuildInfo.swift"
  cat > "$STUB" << 'SWIFT'
enum SwiftTermBuildInfo {
    static let tag = ""
    static let branch = "main"
    static let version = "local"
}

enum SwiftTermTerminfo {
    static let xtgettcapReplies: [String: String] = [:]
}
SWIFT

  local SOURCES_LIST="$DEPS_DIR/swiftterm_sources.txt"
  find "$SWIFTTERM_DIR/Sources/SwiftTerm" -name '*.swift' | sort > "$SOURCES_LIST"

  echo "==> Compiling SwiftTerm..."
  swiftc \
    -emit-module -emit-library \
    -module-name SwiftTerm \
    -module-link-name SwiftTerm \
    -o "$DEPS_DIR/libSwiftTerm.dylib" \
    -emit-module-path "$DEPS_DIR/SwiftTerm.swiftmodule" \
    -target arm64-apple-macosx13.0 \
    -sdk "$SDK" \
    -O \
    -framework AppKit -framework Foundation -framework CoreText -framework CoreGraphics -framework QuartzCore -framework Metal -framework UniformTypeIdentifiers \
    -parse-as-library \
    $(cat "$SOURCES_LIST") "$STUB"

  echo "==> Compiling NativeTerm..."
  APP_SOURCES=$(find Sources/NativeTerm -name '*.swift' | sort)
  swiftc \
    -o "$DEPS_DIR/$APP_NAME" \
    -I "$DEPS_DIR" -L "$DEPS_DIR" -lSwiftTerm \
    -module-name "$APP_NAME" \
    -target arm64-apple-macosx13.0 \
    -sdk "$SDK" \
    -framework AppKit -framework Foundation -framework Security \
    -parse-as-library \
    -O \
    -Xlinker -rpath -Xlinker @executable_path \
    $APP_SOURCES

  package_bundle "$DEPS_DIR/$APP_NAME" "$DEPS_DIR/libSwiftTerm.dylib"
}

# Prepare patched SwiftTerm before either build path starts so both use the same dependency.
prepare_swiftterm

# Try SPM first; fall back to manual build (works around broken CLT SPM manifest linking on some systems).
if build_with_swiftpm; then
  package_bundle "$BUILD_DIR/$APP_NAME" ""
  exit 0
else
  echo "==> SwiftPM build failed (see build/swiftpm-build.log). Falling back..."
  build_manual
  exit 0
fi
