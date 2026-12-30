#!/bin/bash
# run by xcode cloud after it clones the repo: fail its `tests` workflow when Reader.xcodeproj is
# not what project.yml generates, since xcode cloud builds the committed project
set -euo pipefail

if [ "${CI_WORKFLOW:-}" != tests ]; then
  exit 0
fi

# pinned: each xcodegen release writes the project a little differently
version=2.46.0
sha256=4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806

scratch=$(mktemp -d)
curl -fsSL --retry 3 "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" -o "$scratch/xcodegen.zip"
echo "$sha256  $scratch/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$scratch/xcodegen.zip" -d "$scratch"

# xcodegen names a group after the repo's folder, which xcode cloud calls `repository`, so
# generate in a copy named as the committed project has it
mkdir "$scratch/reader"
cp -R ../../. "$scratch/reader"
cd "$scratch/reader/apple"
cp -R Reader.xcodeproj "$scratch/committed.xcodeproj"
"$scratch/xcodegen/bin/xcodegen" generate
if ! diff -r "$scratch/committed.xcodeproj" Reader.xcodeproj; then
  echo "error: Reader.xcodeproj is out of date: run xcodegen generate in apple/ and commit it."
  exit 1
fi
