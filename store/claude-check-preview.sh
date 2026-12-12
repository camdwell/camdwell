#!/bin/bash
# Checks an App Store app preview video against Apple's written specification (read 11 Dec 2026 from
# developer.apple.com: app-previews page, app-preview-specifications, review guidelines 2.3).
# Usage: claude-check-preview.sh <file.mp4> [outdir]   -> prints PASS/FAIL lines and writes corner crops to look at.
# It cannot judge content: always look at the corner crops and a contact sheet yourself (see store/listing.md).
f="$1"; out="${2:-$(dirname "$f")/claude-check-$(basename "$f" .mp4)}"; mkdir -p "$out"
[ -f "$f" ] || { echo "usage: $0 file.mp4 [outdir]"; exit 2; }
v=$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,profile,level,width,height,avg_frame_rate,pix_fmt,duration -of default=nw=1 "$f")
a=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels -of default=nw=1 "$f")
g() { printf "%s\n%s\n" "$v" "$a" | sed -n "s/^$1=//p" | head -1; }
w=$(g width); h=$(g height); d=$(g duration); fr=$(g avg_frame_rate); sz=$(stat -f %z "$f" 2>/dev/null || stat -c %s "$f")
fails=0; ok() { echo "PASS  $1"; }; no() { echo "FAIL  $1"; fails=$((fails+1)); }
case "${w}x${h}" in 886x1920|1920x886|1080x1920|1920x1080|750x1334|1334x750|1200x1600|1600x1200|900x1200|1200x900) ok "size ${w}x${h} is an accepted preview size (iPhone 886x1920 / iPad 13in 1200x1600 are the ones we use)";; *) no "size ${w}x${h} is not an accepted preview size";; esac
awk -v d="$d" 'BEGIN{exit !(d>=15 && d<=30)}' && ok "length ${d}s is within 15-30 s" || no "length ${d}s is outside 15-30 s"
awk -v r="$fr" 'BEGIN{split(r,a,"/"); exit !(a[1]/a[2]<=30.001)}' && ok "frame rate $fr is at most 30" || no "frame rate $fr is above 30"
[ "$(g codec_name | head -1)" = h264 ] && ok "video codec H.264" || no "video codec is not H.264"
[ "$(g profile)" = High ] && [ "$(g level)" -le 40 ] && ok "H.264 High profile, level $(g level) (at most 4.0)" || no "H.264 profile/level is not High, up to level 4.0"
[ "$(g pix_fmt)" = yuv420p ] && ok "yuv420p, progressive" || no "pixel format $(g pix_fmt)"
[ "$sz" -lt 500000000 ] && ok "file size $((sz/1000000)) MB is under 500 MB" || no "file is 500 MB or more"
sr=$(echo "$a" | sed -n 's/^sample_rate=//p'); ch=$(echo "$a" | sed -n 's/^channels=//p'); ac=$(echo "$a" | sed -n 's/^codec_name=//p')
[ "$ac" = aac ] && { [ "$sr" = 44100 ] || [ "$sr" = 48000 ]; } && [ "$ch" = 2 ] && ok "audio AAC stereo ${sr} Hz" || no "audio is not AAC stereo at 44.1/48 kHz (found: ${ac:-none} ${sr:-} ${ch:-})"
# corners: four crops from three moments, brightened, for the human eye (status bar, date, resize handle, rounded corner marks)
for t in 2 10 20; do ffmpeg -v error -y -ss $t -i "$f" -frames:v 1 "$out/frame-$t.png"; done
for t in 2 10 20; do ffmpeg -v error -y -i "$out/frame-$t.png" -filter_complex "[0]crop=240:240:0:0[a];[0]crop=240:240:$((w-240)):0[b];[0]crop=240:240:0:$((h-240))[c];[0]crop=240:240:$((w-240)):$((h-240))[d];[a][b][c][d]hstack=4,eq=gamma=2.2:contrast=1.4" "$out/corners-$t.png"; done
ffmpeg -v error -y -i "$f" -vf "fps=1/2,scale=200:-1,tile=8x2" -frames:v 1 "$out/contact-sheet.png"
echo "Look at: $out/corners-*.png (any bezel, notch, resize handle, date, hand?) and $out/contact-sheet.png"
[ $fails = 0 ] && echo "SPEC: all checks pass" || echo "SPEC: $fails check(s) failed"; exit $fails
