#!/bin/sh
# Re-signs a built setPilot.app with a code-signing identity (a self-signed certificate, say), so
# every build has the same designated requirement and privacy permissions (Local Network and the
# like) and Keychain access carry over from one build to the next. Ad-hoc signatures change with
# every build, so those are asked for again each time.
#
# Each piece of code is signed inside out, keeping the identifier, entitlements, flags and runtime
# options the build gave it.
#
# Usage: tools/resign-mac.sh <path to setPilot.app> <identity> [keychain]
set -eu

app=$1
identity=$2
keychain=${3:-}

sign() {
    if [ -n "$keychain" ]; then
        codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
            --preserve-metadata=identifier,entitlements,flags,runtime "$1"
    else
        codesign --force --sign "$identity" --timestamp=none \
            --preserve-metadata=identifier,entitlements,flags,runtime "$1"
    fi
}

# Helpers (the command-line tool), then extensions and frameworks, then the app itself.
for item in "$app"/Contents/Helpers/* "$app"/Contents/PlugIns/*.appex "$app"/Contents/Frameworks/*; do
    [ -e "$item" ] || continue
    sign "$item"
done
sign "$app"

codesign --verify --strict --deep --verbose=2 "$app"
codesign -d -r- "$app"
