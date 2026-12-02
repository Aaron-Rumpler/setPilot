#!/bin/sh
# Re-signs a built setPilot.app with a code-signing identity (a self-signed certificate, say), so
# every build has the same designated requirement and privacy permissions (Local Network and the
# like) and Keychain access carry over from one build to the next. Ad-hoc signatures change with
# every build, so those are asked for again each time.
#
# Each piece of code is signed inside out, keeping the identifier, entitlements, flags and runtime
# options the build gave it, except get-task-allow: Xcode adds that for debugging, and it would let
# other processes attach to a build that keeps its Keychain access from one build to the next.
#
# Usage: tools/resign-mac.sh <path to setPilot.app> <identity> [keychain]
set -eu

app=$1
identity=$2
keychain=${3:-}

entitlements=$(mktemp "${TMPDIR:-/tmp}/entitlements.XXXXXX")
trap 'rm -f "$entitlements"' EXIT

sign() {
    # The entitlements it has now, less get-task-allow (none at all leaves the file empty).
    codesign -d --entitlements - --xml "$1" > "$entitlements" 2>/dev/null || : > "$entitlements"
    if [ -s "$entitlements" ]; then
        /usr/libexec/PlistBuddy -c "Delete :com.apple.security.get-task-allow" "$entitlements" \
            > /dev/null 2>&1 || true
        set -- "$1" --entitlements "$entitlements"
    fi
    if [ -n "$keychain" ]; then
        set -- "$@" --keychain "$keychain"
    fi
    target=$1
    shift
    codesign --force --sign "$identity" --timestamp=none \
        --preserve-metadata=identifier,flags,runtime "$@" "$target"
}

# Helpers (the command-line tool), then extensions and frameworks, then the app itself.
for item in "$app"/Contents/Helpers/* "$app"/Contents/PlugIns/*.appex "$app"/Contents/Frameworks/*; do
    [ -e "$item" ] || continue
    sign "$item"
done
sign "$app"

codesign --verify --strict --deep --verbose=2 "$app"
codesign -d -r- "$app"
for item in "$app" "$app"/Contents/Helpers/* "$app"/Contents/PlugIns/*.appex; do
    [ -e "$item" ] || continue
    if codesign -d --entitlements - --xml "$item" 2>/dev/null | grep -q get-task-allow; then
        echo "$item still has get-task-allow" >&2
        exit 1
    fi
done
