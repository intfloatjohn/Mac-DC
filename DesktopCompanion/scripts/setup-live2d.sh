#!/bin/bash
# Downloads Live2D's Cubism SDK for Native (Core + Framework + free sample models) from live2d.com and installs it
# where Package.swift looks for it. The SDK is proprietary and is NOT redistributed with this project.
# Usage: scripts/setup-live2d.sh [--yes] [--no-build]
#   --yes       accept the licenses without the prompt
#   --no-build  only install; don't rebuild the app
set -euo pipefail

VERSION="5-r.4.1"
URL="https://cubism.live2d.com/sdk-native/bin/CubismSdkForNative-${VERSION}.zip"
SHA256="b71ec6bafc6578cce3b4cbbaa42a1cb51ae6eb477557932b02d22af957e733c7"

cd "$(dirname "$0")/.."    # DesktopCompanion/

cat <<TXT
This downloads the Live2D Cubism SDK for Native ${VERSION} (~25 MB) from live2d.com.
By continuing you accept:
  - Live2D Proprietary Software License Agreement (Cubism Core)
    https://www.live2d.com/eula/live2d-proprietary-software-license-agreement_en.html
  - Live2D Open Software License (Cubism Framework)
    https://www.live2d.com/eula/live2d-open-software-license-agreement_en.html
  - Free Material License Agreement (sample models)
    https://www.live2d.com/eula/live2d-free-material-license-agreement_en.html
They are free for individuals and small businesses; read them before distributing anything.
TXT
YES=0; BUILD=1
for arg in "$@"; do
  case "$arg" in --yes) YES=1 ;; --no-build) BUILD=0 ;; esac
done
if [[ $YES -eq 0 ]]; then
  read -r -p "Type 'yes' to accept and download: " answer
  [[ "$answer" == "yes" ]] || { echo "Cancelled."; exit 1; }
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
echo "Downloading…"
curl -fL --progress-bar -o "$tmp/sdk.zip" "$URL"
echo "${SHA256}  $tmp/sdk.zip" | shasum -a 256 -c - >/dev/null || { echo "Checksum mismatch — not the expected official package."; exit 1; }
ditto -x -k "$tmp/sdk.zip" "$tmp/x"
src="$tmp/x/CubismSdkForNative-${VERSION}"

dest="ThirdParty/CubismSdkForNative-${VERSION}"
rm -rf "$dest"
mkdir -p "$dest/Core/lib"
cp -R "$src/Core/include" "$dest/Core/"
cp -R "$src/Core/lib/macos" "$dest/Core/lib/"
cp -R "$src/Framework" "$dest/"
cp "$src/LICENSE.md" "$src/NOTICE.md" "$src/README.md" "$dest/" 2>/dev/null || true

mkdir -p Assets/Live2D
for model in "$src"/Samples/Resources/*/; do
  name="$(basename "$model")"
  [[ -e "Assets/Live2D/$name" ]] || cp -R "$model" "Assets/Live2D/$name"
done

echo "Installed SDK to $dest and sample models to Assets/Live2D."

# SwiftPM caches the evaluated Package.swift by its text, so it would not notice the new SDK folder.
# Clearing that cache (it is only a cache) makes the next build include Live2D, and later builds keep it.
rm -rf "$HOME/Library/Caches/org.swift.swiftpm/manifests" .build/manifest.pif

if [[ $BUILD -eq 1 ]]; then
  echo "Building with Live2D support…"
  swift build -c release
  echo "Done. Start it with: .build/release/DesktopCompanion"
else
  echo "Now rebuild:  swift build -c release"
fi
