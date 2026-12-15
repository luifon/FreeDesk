#!/usr/bin/env bash
# Build one stable GitHub release. Keep the feed and archive together.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?usage: package-release.sh vMAJOR.MINOR.PATCH}"
[[ "$tag" == v* && "$(uname -m)" == arm64 ]] || exit 2
export FREEDESK_VERSION="${tag#v}"
tools/build-app.sh
bin=.build/artifacts/sparkle/Sparkle/bin
account=dev.freedesk.app
key="$(plutil -extract SUPublicEDKey raw FreeDesk.app/Contents/Info.plist)"
[[ "$("$bin/generate_keys" --account "$account" -p)" == "$key" ]] || {
    echo "This Mac does not have the FreeDesk release key" >&2
    exit 1
}
out=".build/releases/$tag"
mkdir -p .build/releases
stage="$(mktemp -d .build/releases/staging.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
archive="FreeDesk-$FREEDESK_VERSION-arm64.zip"
ditto -c -k --keepParent --norsrc FreeDesk.app "$stage/$archive"
url="https://github.com/luifon/FreeDesk/releases/download/$tag/"
"$bin/generate_appcast" --account "$account" --download-url-prefix "$url" "$stage"
feed="$stage/appcast.xml"
grep -Fq "$url$archive" "$feed"
"$bin/sign_update" --account "$account" --verify "$feed"
signature="$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")"
test -n "$signature"
"$bin/sign_update" --account "$account" --verify "$stage/$archive" "$signature"
mkdir -p "$out"
mv "$feed" "$stage/$archive" "$out/"
echo "Verified release files in app/$out"
