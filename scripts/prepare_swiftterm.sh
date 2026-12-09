#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPS_DIR="$ROOT/.deps"
SWIFTTERM_DIR="$DEPS_DIR/SwiftTerm"
PATCH_FILE="$ROOT/patches/swiftterm-native-term.patch"

SWIFTTERM_REF="2b534ab8baa1b692f53e820cfebf05f1acaa5085"
EXPECTED_PATCH_SHA="89af1010a4536acf1dc7c6bcce59ba786dc5a5d9970937aaefe0236dddd5385c"
REPO_URL="https://github.com/migueldeicaza/SwiftTerm.git"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

echo "==> Preparing pinned SwiftTerm dependency..."

[[ -f "$PATCH_FILE" ]] || fail "SwiftTerm patch not found."

ACTUAL_PATCH_SHA="$(shasum -a 256 "$PATCH_FILE" | awk '{print $1}')"
[[ "$ACTUAL_PATCH_SHA" == "$EXPECTED_PATCH_SHA" ]] ||
    fail "SwiftTerm patch checksum mismatch."

mkdir -p "$DEPS_DIR"

if [[ ! -e "$SWIFTTERM_DIR" ]]; then
    echo "==> Cloning SwiftTerm..."
    git clone "$REPO_URL" "$SWIFTTERM_DIR"
    git -C "$SWIFTTERM_DIR" checkout --detach "$SWIFTTERM_REF"
elif [[ ! -d "$SWIFTTERM_DIR/.git" ]]; then
    fail "Existing SwiftTerm directory is not a Git checkout."
fi

ACTUAL_REF="$(git -C "$SWIFTTERM_DIR" rev-parse HEAD)"
[[ "$ACTUAL_REF" == "$SWIFTTERM_REF" ]] ||
    fail "Unexpected SwiftTerm revision: $ACTUAL_REF"

git -C "$SWIFTTERM_DIR" diff --cached --quiet ||
    fail "SwiftTerm has staged changes."

if git -C "$SWIFTTERM_DIR" diff --quiet; then
    echo "==> Applying NativeTerm SwiftTerm patch..."
    git -C "$SWIFTTERM_DIR" apply --check "$PATCH_FILE" ||
        fail "Patch cannot be applied cleanly."
    git -C "$SWIFTTERM_DIR" apply "$PATCH_FILE"
else
    echo "==> Checking existing SwiftTerm modifications..."
    git -C "$SWIFTTERM_DIR" apply --reverse --check "$PATCH_FILE" ||
        fail "SwiftTerm contains unexpected modifications."
    echo "==> NativeTerm patch is already applied."
fi

EXPECTED_FILES="$(printf '%s\n' \
    'Sources/SwiftTerm/Locked.swift' \
    'Sources/SwiftTerm/Mac/MacLocalTerminalView.swift')"

ACTUAL_FILES="$(git -C "$SWIFTTERM_DIR" diff --name-only | LC_ALL=C sort)"

[[ "$ACTUAL_FILES" == "$EXPECTED_FILES" ]] ||
    fail "SwiftTerm contains unexpected modified files."

git -C "$SWIFTTERM_DIR" diff --check ||
    fail "SwiftTerm patch has whitespace errors."

CURRENT_PATCH="$DEPS_DIR/swiftterm-current.patch"
git -C "$SWIFTTERM_DIR" diff --binary > "$CURRENT_PATCH"

if ! cmp -s "$PATCH_FILE" "$CURRENT_PATCH"; then
    rm -f "$CURRENT_PATCH"
    fail "SwiftTerm working-tree diff differs from approved patch."
fi

rm -f "$CURRENT_PATCH"

echo "==> SwiftTerm ready."
echo "==> Revision: $ACTUAL_REF"
echo "==> Patch SHA-256: $ACTUAL_PATCH_SHA"
