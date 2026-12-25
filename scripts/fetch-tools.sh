#!/bin/bash
# Builds ffmpeg and fetches ExifTool, so Klatka.app runs on a Mac without Homebrew. Once, about two minutes.
# ffmpeg is built without any GPL parts (LGPL 2.1 or later) and uses Apple's media engine.
set -euo pipefail
cd "$(dirname "$0")/.."; T="$(pwd)/Tools"; mkdir -p "$T"
FF=8.1.4; FFSUM=8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
EX=13.71; EXSUM=1311af6c025f3bb998a73c874a29df5684e99b2aa2f6c6cac975fa5d287bff85
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
get() { curl -fL --progress-bar "$1" -o "$2"; echo "$3  $2" | shasum -a 256 -c - >/dev/null || { echo "$1 is not the file it should be"; exit 1; }; }
if [ ! -x "$T/ffprobe" ]; then
  get "https://ffmpeg.org/releases/ffmpeg-$FF.tar.xz" "$W/ff.tar.xz" $FFSUM; mkdir "$W/ff" "$W/build"; tar xf "$W/ff.tar.xz" -C "$W/ff" --strip-components 1
  O="--arch=arm64 --cc=clang --extra-cflags=-mmacosx-version-min=26.0 --extra-ldflags=-mmacosx-version-min=26.0 --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-pthreads --disable-doc --disable-ffplay --disable-debug --disable-network --disable-devices"
  (cd "$W/build"; "$W/ff/configure" --prefix=/usr/local $O > conf.log; make -j6 > make.log 2>&1)
  cp "$W/build/ffmpeg" "$W/build/ffprobe" "$T/"; cp "$W/ff/COPYING.LGPLv2.1" "$T/ffmpeg-LICENSE.txt"
  printf 'ffmpeg %s, https://ffmpeg.org/releases/ffmpeg-%s.tar.xz\nBuilt unchanged with: ./configure %s\n' $FF $FF "$O" > "$T/ffmpeg-SOURCE.txt"
fi
if [ ! -d "$T/exiftool" ]; then
  get "https://sourceforge.net/projects/exiftool/files/Image-ExifTool-$EX.tar.gz/download" "$W/ex.tar.gz" $EXSUM; mkdir "$W/ex"; tar xf "$W/ex.tar.gz" -C "$W/ex" --strip-components 1
  mkdir "$T/exiftool"; cp -R "$W/ex/exiftool" "$W/ex/lib" "$W/ex/README" "$T/exiftool/"
fi
echo "Tools are in $T"
