#!/bin/bash
# Tests what happens with a memory card, using a disk image and a profile of its own. Your card, photos and films are not involved.
# scripts/test-cards.sh Klatka.app folder-with-pictures [folder-for-the-test]     (24 JPEGs or more; needs the models, so run the setup of Klatka first)
set -euo pipefail
APP="$1"; PICS="$(cd "$2" && pwd)"; T="${3:-$(mktemp -d)}"; mkdir -p "$T"; T="$(cd "$T" && pwd -P)"; cd "$(dirname "$0")/.."
NAME="KLATKA TEST"; V="/Volumes/$NAME"; [ ! -e "$V" ] || { echo "$V exists already"; exit 1; }
S="$HOME/Library/Application Support"; O="$S/Klatka"; [ -d "$O/Models" ] || O="$S/Kadr"
P="$T/home/Library/Application Support/Klatka"; mkdir -p "$P/Music" "$P/Films" "$T/usual/DCIM/a" "$T/signals"; [ -d "$P/Models" ] || cp -cR "$O/Models" "$P/"
tag() { Tools/exiftool/exiftool -q -overwrite_original "$@"; }
# a song that is silent for eight seconds, like many music videos
python3 - "$T/song.wav" <<'PY'
import array, math, sys, wave
r = 22050; a = array.array("h", [0] * (8 * r))
for i in range(90 * r):
    t = i / r; x = 0.6 * math.exp(-14 * (t % 0.5)) * math.sin(440 * (t % 0.5)) + 0.1 * (1 + t // 30) * math.sin(6.283 * (220 + 55 * (t // 2 % 4)) * t)
    a.append(int(26000 * max(-1, min(1, x))))
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(r); w.writeframes(a.tobytes()); w.close()
PY
afconvert -f m4af -d aac "$T/song.wav" "$P/Music/Quiet Start.m4a"
ls "$PICS" | grep -iE '\.jpe?g$' | head -24 > "$T/list"; [ "$(wc -l < "$T/list")" -ge 24 ] || { echo "24 pictures are needed"; exit 1; }
k=0; while read -r f; do k=$((k+1)); sips -s format jpeg -Z 2400 "$PICS/$f" --out "$T/p$k.jpg" >/dev/null; done < "$T/list"
# 620 small files that only have a date: enough to look like a missing disk
sips -Z 64 "$T/p1.jpg" --out "$T/tiny.jpg" >/dev/null; mkdir -p "$T/many"
for i in $(seq 100 719); do cp -c "$T/tiny.jpg" "$T/many/DSC_0$i.JPG"; done
tag '-DateTimeOriginal<${filename;s/DSC_0(\d)(\d)(\d).*/"2026:12:0".(1+$1%3)." 10:$2$3:00"/e;s/ 10:([6-9])/ 11:0/}' "$T/many"
cp -cR "$T/many/." "$T/usual/DCIM/a/"; mkdir -p "$T/usual/DCIM/b"; for i in $(seq 17 24); do cp -c "$T/p$i.jpg" "$T/usual/DCIM/b/U$i.jpg"; tag "-DateTimeOriginal=2026:11:10 12:$i:00" "$T/usual/DCIM/b/U$i.jpg"; done
# what the camera takes after the card was emptied, some of it with names that were there before
mkdir -p "$T/fresh"; for i in $(seq 16); do cp "$T/p$i.jpg" "$T/fresh/DSC_0$((703+i)).JPG"; done
tag '-DateTimeOriginal<${filename;s/DSC_07(\d\d).*/2026:12:20 14:$1:00/}' "$T/fresh"
printf '{"host":"","port":22,"user":"","root":"%s","guardPath":"","language":"en"}' "$T/usual" > "$P/nas.json"
rm -f "$T/card.dmg"; hdiutil create -quiet -size 300m -fs ExFAT -volname "$NAME" "$T/card.dmg"
on() { hdiutil attach -quiet "$T/card.dmg"; }; off() { [ ! -e "$V" ] || hdiutil detach -quiet "$V" || true; }; A=; trap '[ -z "$A" ] || kill $A 2>/dev/null || true; off' EXIT
on; mkdir -p "$V/DCIM/100TEST"; cp -X "$T/many/"*.JPG "$V/DCIM/100TEST/"; off
CFFIXED_USER_HOME="$T/home" "$APP/Contents/MacOS/Klatka" --exercise --cards --check --signals "$T/signals" > "$T/said.txt" 2>&1 & A=$!
did=""; for i in $(seq 900); do
    kill -0 $A 2>/dev/null || break
    w=$(grep '^DO ' "$T/said.txt" | tail -1 | cut -c4- || true)
    if [ -n "$w" ] && [ "$w" != "$did" ]; then
        case $w in
        insert|again) on;;
        refill) rm "$V/DCIM/100TEST/"*; cp -X "$T/fresh/"* "$V/DCIM/100TEST/";;
        wipe) rm "$V/DCIM/100TEST/"*; cp -X "$T/p20.jpg" "$V/DCIM/100TEST/DSC_0800.JPG"; Tools/exiftool/exiftool -q -overwrite_original "-DateTimeOriginal=2026:12:20 15:00:00" "$V/DCIM/100TEST/DSC_0800.JPG";;
        empty) rm -r "$T/usual/DCIM/a";;
        esac; touch "$T/signals/$w"; did=$w
    fi; sleep 0.1
done
if kill -0 $A 2>/dev/null; then kill $A; echo "stopped after 90 s"; fi
wait $A && R=0 || R=$?
grep -E '^(ok|FAIL|ALL|[0-9]+ FAILED)' "$T/said.txt" || tail -5 "$T/said.txt"; exit $R
