#!/usr/bin/env bash
# Builds dist/Multiplears.app and dist/Multiplears.zip. Without settings the app gets an ad-hoc
# signature, so other Macs warn before they open it.
#
# For a release, set SIGN_IDENTITY to a "Developer ID Application" certificate in the keychain and
# NOTARY_PROFILE to a profile saved with `xcrun notarytool store-credentials`. The script then also
# notarizes the app. No secret goes on the command line.
# A Developer ID signature shows the certificate holder's name to everyone who has the app.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

swift build -c release --product MultiplearsApp
app=dist/Multiplears.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# The licenses have to travel with the app.
cp assets/AppIcon.icns LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
cp Sources/MultiplearsApp/Info.plist "$app/Contents/Info.plist"
cp "$(swift build -c release --show-bin-path)/MultiplearsApp" "$app/Contents/MacOS/"

# Debug symbols contain the builder's home folder path, which must not ship.
strip -S -x "$app/Contents/MacOS/MultiplearsApp"
if strings -a "$app/Contents/MacOS/MultiplearsApp" | grep -E '/Users/[^/]+/'; then
    echo "The binary contains a home folder path." >&2
    exit 1
fi

zip=dist/Multiplears.zip
pack() {
    rm -f "$zip"
    ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$zip"
}

# The hardened runtime keeps other programs from loading code into the app and using its audio permission.
if [ -z "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --sign - "$app"
    pack
    echo "Built $app and $zip. Other Macs will warn that the app is not notarized."
    exit 0
fi

codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
codesign --verify --strict "$app"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to notarize a signed build}"

pack
xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
# The ticket is inside the app now, so the archive has to be made again.
pack
spctl --assess --type execute "$app"
echo "Built $zip, ready to publish"
