#!/usr/bin/env bash
# Repair an HEVC MKV from the broken Tdarr VAAPI encoder (two SPSs that disagree:
# header 1080, keyframes 1088 uncropped). Lossless: the video bitstream is kept,
# only the SPS crop is rewritten and the header rebuilt from the keyframe SPS.
#
#   hevc-fix.sh IN.mkv OUT.mkv WORKDIR
# Exit 0 = repaired and verified, 3 = not broken (nothing written), else error.
set -euo pipefail
in=$1 out=$2 work=$3
mkdir -p "$work"

IFS=x read -r W H < <(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$in")
IFS=x read -r FW FH < <(ffprobe -v error -select_streams v:0 -read_intervals %+#1 -show_entries frame=width,height -of csv=p=0:s=x "$in")
if [ "$W" = "$FW" ] && [ "$H" = "$FH" ]; then
  echo "not broken: ${W}x${H}"; exit 3
fi

# Coded size from the keyframe's own SPS (the last one ffmpeg traces).
trace=$(ffmpeg -hide_banner -i "$in" -map 0:v:0 -frames:v 1 -c copy -bsf:v trace_headers -f null - 2>&1)
CW=$(grep pic_width_in_luma_samples <<<"$trace" | tail -1 | awk '{print $NF}')
CH=$(grep pic_height_in_luma_samples <<<"$trace" | tail -1 | awk '{print $NF}')
cr=$((CW - W)) cb=$((CH - H))
[ "$cr" -ge 0 ] && [ "$cb" -ge 0 ] || { echo "odd sizes: header ${W}x${H}, coded ${CW}x${CH}"; exit 1; }
echo "header ${W}x${H}, decodes ${FW}x${FH}, coded ${CW}x${CH}: crop right $cr bottom $cb"

# The video track (mkvmerge's numbering) and the header fields a raw stream
# loses: frame rate, aspect, colour, language, name, flags.
info=$(mkvmerge -J "$in")
vid=$(jq '[.tracks[] | select(.type=="video")][0].id' <<<"$info")
mapfile -t trackopts < <(jq -r --argjson id "$vid" '
  (.tracks[] | select(.id == $id) | .properties) as $p
  | [ "--language", "0:\($p.language // "und")" ]
  + (if $p.track_name then ["--track-name", "0:\($p.track_name)"] else [] end)
  + (if $p.default_duration then ["--default-duration", "0:\($p.default_duration)ns"] else [] end)
  + (if $p.display_dimensions then ["--display-dimensions", "0:\($p.display_dimensions)"] else [] end)
  + (if $p.color_range then ["--color-range", "0:\($p.color_range)"] else [] end)
  + (if $p.color_matrix_coefficients then ["--color-matrix-coefficients", "0:\($p.color_matrix_coefficients)"] else [] end)
  + (if $p.color_primaries then ["--color-primaries", "0:\($p.color_primaries)"] else [] end)
  + (if $p.color_transfer_characteristics then ["--color-transfer-characteristics", "0:\($p.color_transfer_characteristics)"] else [] end)
  + (if $p.chroma_siting then ["--chroma-siting", "0:\($p.chroma_siting)"] else [] end)
  + ["--default-track-flag", "0:\(if $p.default_track == false then 0 else 1 end)"]
  | .[]' <<<"$info")

# One read of the original over the network: its video, crop rewritten, into a
# local MKV (keeps the timestamps), then a raw stream from that.
ffmpeg -hide_banner -loglevel error -y -i "$in" -map 0:v:0 -c copy \
  -bsf:v "hevc_metadata=crop_right=$cr:crop_bottom=$cb" "$work/v.mkv"
ffmpeg -hide_banner -loglevel error -y -i "$work/v.mkv" -c copy -f hevc "$work/v.hevc"

# The Annex B muxer may put the old header's VPS/SPS/PPS in front of the first
# keyframe's own. Look only at the NALs before the first picture (type < 32):
# with two VPSs there, cut everything before the second.
cut=$(head -c 1048576 "$work/v.hevc" | od -An -v -tx1 | tr -s ' \n' ' ' | awk '{
  for (i = 1; i + 3 <= NF; i++) if ($i == "00" && $(i+1) == "00" && $(i+2) == "01") {
    t = int(strtonum("0x" $(i+3)) / 2) % 64
    if (t < 32) break
    if (t == 32 && ++vps == 2) { s = i - 1; if (i > 1 && $(i-1) == "00") s--; print s; exit }
  }
}')
if [ -n "$cut" ]; then
  echo "cutting $cut bytes of stale parameter sets"
  tail -c +$((cut + 1)) "$work/v.hevc" > "$work/v2.hevc"
  rm "$work/v.hevc"
else
  mv "$work/v.hevc" "$work/v2.hevc"
fi
pin=$(ffprobe -v error -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$work/v.mkv")

mkvextract "$work/v.mkv" timestamps_v2 "0:$work/ts.txt" >/dev/null
if [ "${MUX:-mkvmerge}" = ffmpeg ]; then
  # For files the default mux fails on: mkvmerge exits on its warnings about
  # bad audio data, and -D drops every video track, cover-art PNGs included.
  # Here mkvmerge builds only the video, and ffmpeg copies everything else from
  # the original exactly as it is.
  [ "$(ffprobe -v error -select_streams 0 -show_entries stream=codec_name -of csv=p=0 "$in")" = hevc ] ||
    { echo "stream 0 isn't the hevc video"; exit 1; }
  mkvmerge -q -o "$work/fixedv.mkv" --timestamps "0:$work/ts.txt" "${trackopts[@]}" "$work/v2.hevc"
  # -copyts: ffmpeg otherwise zeroes each input's start separately, so a video
  # starting after the audio (0.083s on Doctor Strange) would move 2 frames early.
  ffmpeg -hide_banner -loglevel error -y -copyts -i "$work/fixedv.mkv" -i "$in" \
    -map 0:v:0 -map 1 -map -1:0 -map_metadata 1 -map_chapters 1 -c copy "$out"
  rm -f "$work/fixedv.mkv"
else
  mkvmerge -q -o "$out" --timestamps "0:$work/ts.txt" "${trackopts[@]}" \
    "$work/v2.hevc" -D "$in"
fi
# --timestamps wins over --default-duration in mkvmerge; set the frame rate after.
dd=$(jq --argjson id "$vid" '.tracks[] | select(.id == $id) | .properties.default_duration // empty' <<<"$info")
[ -z "$dd" ] || mkvpropedit -q "$out" --edit track:v1 --set "default-duration=$dd"

# --- Verify ---
IFS=x read -r OW OH < <(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$out")
IFS=x read -r OFW OFH < <(ffprobe -v error -select_streams v:0 -read_intervals %+#1 -show_entries frame=width,height -of csv=p=0:s=x "$out")
nsps=$(ffmpeg -hide_banner -i "$out" -map 0:v:0 -frames:v 1 -c copy -bsf:v trace_headers -f null - 2>&1 | grep pic_height_in_luma_samples | awk '{print $NF}' | sort -u | wc -l)
pout=$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$out")
sin=$(ffprobe -v error -show_entries stream=index -of csv=p=0 "$in" | wc -l)
sout=$(ffprobe -v error -show_entries stream=index -of csv=p=0 "$out" | wc -l)
din=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in")
dout=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$out")
ok=1
[ "$OW $OH" = "$W $H" ] || { echo "FAIL header ${OW}x${OH}"; ok=0; }
[ "$OFW $OFH" = "$W $H" ] || { echo "FAIL decodes ${OFW}x${OFH}"; ok=0; }
[ "$nsps" = 1 ] || { echo "FAIL $nsps different SPS heights"; ok=0; }
[ "$pin" = "$pout" ] || { echo "FAIL packets $pin -> $pout"; ok=0; }
[ "$sin" = "$sout" ] || { echo "FAIL streams $sin -> $sout"; ok=0; }
codecs() { ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$1" | tr '\n' ' '; }
[ "$(codecs "$in")" = "$(codecs "$out")" ] || { echo "FAIL stream codecs/order differ"; ok=0; }
awk -v a="$din" -v b="$dout" 'BEGIN{d=a-b; if (d<0) d=-d; exit !(d<0.5)}' || { echo "FAIL duration $din -> $dout"; ok=0; }
ddin=$(jq --argjson id "$vid" '.tracks[] | select(.id == $id) | .properties.default_duration' <<<"$info")
ddout=$(mkvmerge -J "$out" | jq '[.tracks[] | select(.type=="video")][0].properties.default_duration')
[ "$ddin" = "$ddout" ] || { echo "FAIL frame duration $ddin -> $ddout"; ok=0; }
# 200 decoded frames from the start and from the middle, pixel for pixel (the
# original cropped to the header size).
frames() { # file seek [crop]
  ffmpeg -hide_banner -loglevel error -ss "$2" -i "$1" -map 0:v:0 -frames:v 200 \
    -fps_mode passthrough ${3:+-vf "$3"} -f framemd5 - | grep -v '^#' | awk -F, '{print $NF}'
}
mid=$(awk -v d="$din" 'BEGIN{print int(d / 2)}')
for at in 0 "$mid"; do
  cmp -s <(frames "$in" "$at" "crop=$W:$H:0:0") <(frames "$out" "$at") ||
    { echo "FAIL frames differ at ${at}s"; ok=0; }
done
rm -f "$work/v.mkv" "$work/v.hevc" "$work/v2.hevc" "$work/ts.txt"
[ "$ok" = 1 ] || exit 1
echo "verified: ${W}x${H}, $pout packets, $sout streams, ${dout}s"
