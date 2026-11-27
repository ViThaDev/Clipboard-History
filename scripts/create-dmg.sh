#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
output_dir="$project_dir/dist"
dmg_name="${CLIPBOARD_DMG_NAME:-Clipboard History Installer.dmg}"
output_dmg="$output_dir/$dmg_name"
build_mode="${1:-}"
local_identity_name="${CLIPBOARD_LOCAL_IDENTITY:-}"

case "$build_mode" in
    --local)
        if [[ -z "$local_identity_name" ]]; then
            print -u2 "Set CLIPBOARD_LOCAL_IDENTITY or use --adhoc"
            exit 1
        fi
        identity_matches="$(security find-identity -v -p codesigning | awk -v name="$local_identity_name" 'substr($0, length($0) - length(name) - 1) == "\"" name "\"" { print $2 }')"
        if [[ ! "$identity_matches" =~ '^[[:xdigit:]]{40}$' ]]; then
            print -u2 "Local signing identity is missing or ambiguous: $local_identity_name"
            print -u2 "Restore this Apple Development identity in your login Keychain before building a local DMG."
            print -u2 "For a disposable build without persistent permissions, use --adhoc."
            exit 1
        fi
        sign_identity="$identity_matches"
        ;;
    --adhoc)
        sign_identity="-"
        print -u2 "Building an ad-hoc test DMG. macOS permissions will not reliably persist across rebuilt copies."
        ;;
    --release)
        sign_identity="${CLIPBOARD_SIGN_IDENTITY:-}"
        if [[ -z "$sign_identity" || "$sign_identity" == "-" || "$sign_identity" == "$local_identity_name" ]]; then
            print -u2 "Release DMGs require a Developer ID Application identity. Set CLIPBOARD_SIGN_IDENTITY and try again."
            exit 1
        fi
        if ! security find-identity -v -p codesigning | grep -F '"Developer ID Application:' | grep -F -- "$sign_identity" >/dev/null; then
            print -u2 "Developer ID Application identity not found in this Mac's keychain: $sign_identity"
            exit 1
        fi
        ;;
    *)
        print -u2 "Usage: $0 --local | --adhoc | --release"
        exit 2
        ;;
esac

build_dir="$(mktemp -d /private/tmp/clipboard-history-dmg.XXXXXX)"
volume_name="Clipboard History Installer"
mounted_device=""
mount_dir=""
cleanup() {
    if [[ -n "$mount_dir" ]]; then
        hdiutil detach "$mount_dir" >/dev/null 2>&1 || true
    elif [[ -n "$mounted_device" ]]; then
        hdiutil detach "$mounted_device" >/dev/null 2>&1 || true
    fi
    rm -rf "$build_dir"
}
trap cleanup EXIT

if [[ -e "$output_dmg" ]]; then
    print -u2 "Already exists: $output_dmg (move it aside before creating another DMG)"
    exit 1
fi

xcodebuild \
    -project "$project_dir/ClipboardHistory.xcodeproj" \
    -scheme ClipboardHistory \
    -configuration Release \
    -destination 'platform=macOS' \
    -derivedDataPath "$build_dir/DerivedData" \
    CODE_SIGNING_ALLOWED=NO \
    build -quiet

app_path="$build_dir/DerivedData/Build/Products/Release/ClipboardHistory.app"
[[ -f "$app_path/Contents/Resources/AppIcon.icns" ]] || {
    print -u2 "The built app is missing AppIcon.icns"
    exit 1
}

codesign --force --sign "$sign_identity" --timestamp=none "$app_path"
codesign --verify --strict "$app_path"
if [[ "$build_mode" == "--release" ]]; then
    signature_details="$(codesign -dv --verbose=4 "$app_path" 2>&1)"
    if ! print -r -- "$signature_details" | grep -F 'Authority=Developer ID Certification Authority' >/dev/null ||
       ! print -r -- "$signature_details" | grep -F 'Authority=Apple Root CA' >/dev/null; then
        print -u2 "Release signing did not use an Apple-issued Developer ID certificate."
        exit 1
    fi
fi

background_dir="$build_dir/background"
mkdir "$background_dir"
qlmanage -t -s 900 -o "$background_dir" \
    "$project_dir/Packaging/dmg-background.svg" >/dev/null
background_image="$background_dir/dmg-background.svg.png"
[[ -f "$background_image" ]] || {
    print -u2 "Could not render the installer background"
    exit 1
}

work_image="$build_dir/Clipboard History Installer-rw.dmg"
hdiutil create -quiet -size 40m -fs HFS+ -volname "$volume_name" -type UDIF "$work_image"
attach_output="$(hdiutil attach -readwrite -noverify -noautoopen "$work_image")"
mounted_partition="$(print -r -- "$attach_output" | awk -F '\t' '$2 ~ /Apple_HFS/ {print $1}')"
mounted_device="$(print -r -- "$mounted_partition" | sed -E 's/s[0-9]+$//')"
mount_dir="$(print -r -- "$attach_output" | awk -F '\t' '$2 ~ /Apple_HFS/ {print $3}')"
[[ -n "$mounted_device" ]] || {
    print -u2 "Could not mount the installer image"
    exit 1
}
[[ -n "$mount_dir" ]] || {
    print -u2 "Could not find the mounted installer volume"
    exit 1
}
mount_name="${mount_dir:t}"
ditto "$app_path" "$mount_dir/Clipboard History.app"
ln -s /Applications "$mount_dir/Applications"
mkdir "$mount_dir/.background"
cp "$background_image" "$mount_dir/.background/background.png"

osascript - "$mount_name" "$mount_dir" <<'APPLESCRIPT'
on run argv
    set diskName to item 1 of argv
    set diskPath to item 2 of argv
    tell application "Finder"
        tell disk diskName
            open
            delay 1
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set bounds of container window to {100, 100, 1000, 660}
            set options to the icon view options of container window
            set arrangement of options to not arranged
            set icon size of options to 128
            set text size of options to 16
            set background picture of options to (POSIX file (diskPath & "/.background/background.png") as alias)
            set position of item "Clipboard History.app" of container window to {270, 350}
            set position of item "Applications" of container window to {630, 350}
            close
            open
            update without registering applications
            delay 2
        end tell
    end tell
end run
APPLESCRIPT

hdiutil detach "$mount_dir" >/dev/null
mounted_device=""
mount_dir=""
mkdir -p "$output_dir"
hdiutil convert "$work_image" -quiet -format UDZO -o "$output_dmg"
print "Created $output_dmg"
