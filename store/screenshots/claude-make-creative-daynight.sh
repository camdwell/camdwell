#!/bin/zsh
# App Store creative assets, built to Apple's "Creative assets specifications":
#  - Product page header: 3840x1646 PNG, no alpha; art safe area 1646x661 at (1097,493)
#  - Search results: 3:2 between 1920x1280 and 3840x2560 (here 2688x1792 PNG); safe area central
#    (2168x1030 at (836,765) on 3840x2560 = 1517x721 at (585,535) here)
# One clear idea: the same outside car park from the UNV PTZ unit's fixed lens, day (12 Dec 08:33)
# sweeping into night (10 Dec 23:36). Plates blurred. Camera text (OSD) is cropped off.
set -e
G=${1:-/private/tmp/claude-501/s/866959577523/scratchpad}
O=claude-outside; mkdir -p $O
ffmpeg -v error -y -i $G/ptzgrab/wit_54-13.jpg -filter_complex \
 "[0:v]split=3[b][r][t];[r]crop=80:50:152:1152,boxblur=lr=12:lp=4:cr=10:cp=4[R];[t]crop=56:42:712:860,boxblur=lr=10:lp=4:cr=9:cp=4[T];[b][R]overlay=152:1152[b2];[b2][T]overlay=712:860" \
 -frames:v 1 -q:v 2 $O/static-day-13.jpg
D=$O/static-day-13.jpg; N=$O/static-night.jpg
sweep() { # out W H scaleW scaleH cropX cropY mid width
  local out=$1 W=$2 H=$3 sw=$4 sh=$5 cx=$6 cy=$7 mid=$8 bw=$9
  ffmpeg -v error -y -i $D -i $N -filter_complex \
   "[0:v]scale=${sw}:${sh}:flags=lanczos,crop=${W}:${H}:${cx}:${cy},format=gbrp[d];[1:v]scale=${sw}:${sh}:flags=lanczos,crop=${W}:${H}:${cx}:${cy},format=gbrp[n];[d][n]blend=all_expr='A*(1-clip((X-($mid-$bw/2))/$bw\,0\,1))+B*clip((X-($mid-$bw/2))/$bw\,0\,1)',format=rgb24" \
   -frames:v 1 -pix_fmt rgb24 $out
}
sweep claude-header-daynight-3840x1646.png 3840 1646 4032 2280 96 469 1920 700   # source rows 313-1410 (drops OSD and the smeared bottom strip)
sweep claude-search-daynight-2688x1792.png 2688 1792 3884 2196 500 246 1344 520   # source rows 170-1410
