#!/bin/bash
# Packs one installed Windows program into a standalone Mac app, build/<name>.app, with its own copy of a Wine runtime.
#   scripts/pack-app.sh <name> <prefix> <program>
# <prefix> is a Wine prefix the program is already installed in (installed once, e.g. on Linux or with dist/wine), and
# <program> its .exe relative to drive_c, e.g. "Program Files (x86)/MAGIX/Audio Cleaning Lab 2016/AMLab.exe".
# The prefix goes into the app as a read-only template; the first launch copies it to
# ~/Library/Application Support/<id>, so the signature stays intact and settings and trials persist.
#
# PACK_WINE is the runtime, by default dist/wine (x86_64, so it runs through Rosetta on Apple silicon). For an arm64
# runtime with FEX (Wine 11.23 or later, macOS 27), which runs without Rosetta, also set PACK_PROFILE to a Developer ID
# provisioning profile for the loader's App ID $PACK_LOADER_ID (default <id>.wineloader) with the Cross-architecture
# Compatibility Framework capability (com.apple.developer.cross-architecture-support): macOS only loads the arm64
# loader with that entitlement. Signs with the "Developer ID Application" certificate of $NEUTRON_TEAM_ID (ad-hoc
# otherwise) and notarizes with NEUTRON_NOTARIZE=1 as bundle-app.sh does, then writes build/<name>.zip.
# PACK_KEEP_LOADER=1 instead keeps a runtime's already signed arm64 loader (wine.app with its own embedded profile,
# e.g. Bridgeplay's engine) exactly as it is; the entitlement then belongs to that loader's team, not to yours.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
NAME=${1:?usage: pack-app.sh <name> <prefix> <program>}
PREFIX=$(cd "${2:?usage: pack-app.sh <name> <prefix> <program>}" && pwd)
PROGRAM=${3:?usage: pack-app.sh <name> <prefix> <program>}
WINE=${PACK_WINE:-$ROOT/dist/wine}
ID=${PACK_ID:-dev.neutron.app.$(echo "$NAME" | tr -cd 'A-Za-z0-9')}
LOADER_ID=${PACK_LOADER_ID:-$ID.wineloader}
VERSION=${PACK_VERSION:-1.0}
TEAM_ID=${NEUTRON_TEAM_ID:-YNRVHH9NWL}
NOTARY_PROFILE=${NEUTRON_NOTARY_PROFILE:-neutron}
ENTITLEMENTS="$ROOT/scripts/Neutron.entitlements"
APP="$ROOT/build/$NAME.app"
ZIP="$ROOT/build/$NAME.zip"
RES="$APP/Contents/Resources"

[ -x "$WINE/bin/wine" ] || { echo "no Wine runtime at $WINE, run scripts/build.sh or set PACK_WINE" >&2; exit 1; }
[ -f "$PREFIX/drive_c/$PROGRAM" ] || { echo "$PROGRAM is not in $PREFIX/drive_c" >&2; exit 1; }
LOADER=$(find "$WINE/lib/wine" -maxdepth 2 -type d -name wine.app | head -1)
[ -n "$LOADER" ] || { echo "the runtime has no wine.app loader (lib/wine/*-unix/wine.app)" >&2; exit 1; }
ARM64=false
case $LOADER in */aarch64-unix/*) ARM64=true ;; esac
KEEP_LOADER=false
if $ARM64 && [ "${PACK_KEEP_LOADER:-}" = 1 ]; then
    codesign --verify --strict "$LOADER" || { echo "PACK_KEEP_LOADER=1 but $LOADER has no valid signature" >&2; exit 1; }
    [ -f "$LOADER/Contents/embedded.provisionprofile" ] || { echo "PACK_KEEP_LOADER=1 but $LOADER has no embedded profile" >&2; exit 1; }
    KEEP_LOADER=true
elif $ARM64 && [ -z "${PACK_PROFILE:-}" ]; then
    echo "an arm64 runtime needs PACK_PROFILE, a provisioning profile with the cross-architecture entitlement" >&2
    exit 1
fi

rm -rf "$APP" "$ZIP"
mkdir -p "$APP/Contents/MacOS" "$RES"
ditto "$WINE" "$RES/wine"
rm -rf "$RES/wine/include" "$RES/wine/share/man"
ditto "$PREFIX" "$RES/prefix-template"
# absolute links (z: -> /) break the seal; the launcher recreates the drives
rm -rf "$RES/prefix-template/dosdevices" "$RES/prefix-template/.update-timestamp.lock"
# absolute links (the user folders -> /Users/<name>/Documents etc.) would point into another home and make codesign
# follow them into protected folders: keep them as empty folders, relinked to this user's home on first launch
touch "$RES/prefix-template/.template-links"
find "$RES/prefix-template" -type l -print0 | while IFS= read -r -d '' link; do
    target=$(readlink "$link")
    case $target in /*) ;; *) continue ;; esac
    rm "$link" && mkdir -p "$link"
    case $target in /Users/*/?*|/home/*/?*)
        printf '%s\t%s\n' "${link#"$RES/prefix-template/"}" "${target#/*/*/}" >> "$RES/prefix-template/.template-links" ;;
    esac
done
# the user it was installed as, renamed to the Mac user on first launch
for user in "$RES/prefix-template/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] && [ "${user##*/}" != Public ] && { echo "${user##*/}" > "$RES/prefix-template/.template-user"; break; }
done
touch "$RES/prefix-template/.template-user"

cat > "$RES/launch.sh" <<'EOF'
#!/bin/bash
# Starts the packed Windows program; the first launch copies the installed prefix out of the (signed) app.
set -u
RES=$(cd "$(dirname "$0")" && pwd)
. "$RES/pack.conf"
SUP="$HOME/Library/Application Support/$ID"
PFX="$SUP/prefix"
ME=$(id -un)
mkdir -p "$SUP" || exit 1
exec >>"$SUP/launch.log" 2>&1
echo "=== $(date) start, $(uname -m), macOS $(sw_vers -productVersion)"
if [ ! -f "$PFX/.ready" ]; then
    rm -rf "$PFX.partial"
    /usr/bin/ditto "$RES/prefix-template" "$PFX.partial" || exit 1
    # user folders that pointed into the installing user's home point into this user's home
    while IFS=$'\t' read -r rel target; do
        [ -n "$rel" ] && [ -d "$HOME/$target" ] && rmdir "$PFX.partial/$rel" 2>/dev/null && ln -s "$HOME/$target" "$PFX.partial/$rel"
    done < "$PFX.partial/.template-links"
    # the prefix was installed as another user; give the profile this user's name and keep the old one as a link
    TU=$(cat "$RES/prefix-template/.template-user")
    if [ -n "$TU" ] && [ "$TU" != "$ME" ] && [ ! -e "$PFX.partial/drive_c/users/$ME" ]; then
        mv "$PFX.partial/drive_c/users/$TU" "$PFX.partial/drive_c/users/$ME" && ln -s "$ME" "$PFX.partial/drive_c/users/$TU"
    fi
    mkdir -p "$PFX.partial/dosdevices"
    ln -sfn ../drive_c "$PFX.partial/dosdevices/c:"
    ln -sfn / "$PFX.partial/dosdevices/z:"
    rm -rf "$PFX" && mv "$PFX.partial" "$PFX" && touch "$PFX/.ready" || exit 1
fi
export WINEPREFIX="$PFX" WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES=${WINEDLLOVERRIDES:-mscoree,mshtml=;winemenubuilder.exe=d}
export DYLD_FALLBACK_LIBRARY_PATH="$RES/wine/lib${DYLD_FALLBACK_LIBRARY_PATH:+:$DYLD_FALLBACK_LIBRARY_PATH}"
if [ -d "$RES/wine/lib/wine/aarch64-unix" ]; then
    # arm64 Wine: x86 Windows code runs through FEX; settings as in Bridgeplay's launcher
    export WINELOADER="$RES/wine/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
    [ -x "$RES/wine/bin/wineserver-arm64" ] && export WINESERVER="$RES/wine/bin/wineserver-arm64"
    export FEX_HARDWARE_TSO=${FEX_HARDWARE_TSO:-1} FEX_X87REDUCEDPRECISION=${FEX_X87REDUCEDPRECISION:-1}
fi
cd "$PFX/drive_c/$(dirname "$PROGRAM")" || exit 1
"$RES/wine/bin/wine" "$(basename "$PROGRAM")" "$@"
rc=$?
echo "exited $rc"
"$RES/wine/bin/wineserver" -w
exit $rc
EOF
chmod 755 "$RES/launch.sh"
printf 'ID=%q\nPROGRAM=%q\n' "$ID" "$PROGRAM" > "$RES/pack.conf"

# a small universal executable, so macOS starts the app natively on either architecture
LAUNCHER_SRC=$(mktemp -t pack-launcher).c
cat > "$LAUNCHER_SRC" <<'EOF'
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
    char exe[PATH_MAX], real[PATH_MAX], script[PATH_MAX];
    uint32_t size = sizeof exe;
    if (_NSGetExecutablePath(exe, &size) != 0 || !realpath(exe, real)) return 1;
    snprintf(script, sizeof script, "%s/../Resources/launch.sh", dirname(real));
    argv[0] = script;
    execv(script, argv);
    perror(script);
    return 1;
}
EOF
clang -arch arm64 -arch x86_64 -mmacosx-version-min=11.0 -O2 -o "$APP/Contents/MacOS/$NAME" "$LAUNCHER_SRC"
rm -f "$LAUNCHER_SRC"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$($ARM64 && echo 27.0 || echo 15.0)</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>The Windows program may record audio.</string>
</dict>
</plist>
EOF

IDENTITY=$(security find-identity -v -p codesigning | grep "Developer ID Application: .*($TEAM_ID)" | head -1 | awk -F'"' '{print $2}' || true)
SIGN_PLAIN=(codesign --force --options runtime)
if [ -n "$IDENTITY" ]; then
    SIGN_PLAIN+=(--timestamp --sign "$IDENTITY")
    echo "signing as $IDENTITY"
else
    SIGN_PLAIN+=(--sign -)
    echo "no Developer ID Application certificate for team $TEAM_ID in the keychain, signing ad-hoc"
fi
SIGN=("${SIGN_PLAIN[@]}" --entitlements "$ENTITLEMENTS")

# inside-out: every nested Mach-O, the loader app, the launcher, then the app
LOADER_IN_APP="$RES/wine/${LOADER#"$WINE"/}"
find "$RES" -type f -print0 | while IFS= read -r -d '' file; do
    $KEEP_LOADER && case $file in "$LOADER_IN_APP"/*) continue ;; esac
    if file -b "$file" | grep -q "Mach-O"; then
        "${SIGN[@]}" "$file" 2>&1 | grep -v "replacing existing signature" || true
    fi
done
if $KEEP_LOADER; then
    codesign --verify --strict "$LOADER_IN_APP"
    echo "kept the loader's own signature: $(codesign -dv "$LOADER_IN_APP" 2>&1 | grep -E '^(Identifier|TeamIdentifier)=' | tr '\n' ' ')"
elif $ARM64; then
    # the arm64 loader runs only with the cross-architecture entitlement, granted by the embedded profile
    LOADER_ENTITLEMENTS=$(mktemp -t pack-loader).plist
    cp "$ENTITLEMENTS" "$LOADER_ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.cross-architecture-support bool true" \
        -c "Add :com.apple.application-identifier string $TEAM_ID.$LOADER_ID" \
        -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$LOADER_ENTITLEMENTS"
    cp "$PACK_PROFILE" "$LOADER_IN_APP/Contents/embedded.provisionprofile"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $LOADER_ID" "$LOADER_IN_APP/Contents/Info.plist"
    "${SIGN_PLAIN[@]}" --entitlements "$LOADER_ENTITLEMENTS" "$LOADER_IN_APP/Contents/MacOS/wine"
    "${SIGN_PLAIN[@]}" --entitlements "$LOADER_ENTITLEMENTS" "$LOADER_IN_APP"
    rm -f "$LOADER_ENTITLEMENTS"
else
    "${SIGN[@]}" "$RES/wine/${LOADER#"$WINE"/}"
fi
"${SIGN[@]}" "$APP/Contents/MacOS/$NAME"
"${SIGN[@]}" "$APP"
codesign --verify --strict --deep "$APP"

ditto -c -k --keepParent "$APP" "$ZIP"
if [ "${NEUTRON_NOTARIZE:-}" = 1 ] && [ -n "$IDENTITY" ]; then
    result=$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)
    [ "$(plutil -extract status raw - <<< "$result")" = "Accepted" ] || { echo "notarization failed: $result" >&2; exit 1; }
    xcrun stapler staple "$APP"
    rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
fi
echo "built $APP and $ZIP ($(du -sh "$APP" | cut -f1))"
