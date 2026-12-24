#!/usr/bin/env bash
# Release gate: the number in the tag (v1.2.3 or v1.2.3-beta.4) must be the
# version in the files. check-versions.sh first makes sure they all agree.
set -euo pipefail

cd "$(dirname "$0")/.."

./Scripts/check-versions.sh

tag="${1:?usage: check-tag-version.sh <tag>}"
number="${tag#v}"
number="${number%%-*}"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" App/Info.plist)
if [[ "$number" != "$version" ]]; then
    echo "::error::Tag $tag says $number, but App/Info.plist says $version." >&2
    exit 1
fi
echo "OK: tag $tag matches version $version"
