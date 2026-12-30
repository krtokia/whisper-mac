#!/bin/sh
# Downloads the prebuilt whisper.cpp framework into Packages/WhisperCpp (not kept in git).
set -eu
build=b5907
sha=2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c
target="$(cd "$(dirname "$0")/.." && pwd)/Packages/WhisperCpp"
[ -d "$target/whisper.xcframework" ] && exit 0
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fL -o "$work/whisper.zip" \
  "https://github.com/ggml-org/whisper.cpp/releases/download/$build/whisper-$build-xcframework.zip"
echo "$sha  $work/whisper.zip" | shasum -a 256 -c -
unzip -q "$work/whisper.zip" -d "$work"
mv "$work/build-apple/whisper.xcframework" "$target/whisper.xcframework"
