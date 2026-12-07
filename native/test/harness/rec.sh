#!/usr/bin/env bash
# Record one output of the nested Hyprland with wf-recorder, then print frame
# timing statistics (tools/framestats.py).
#   rec.sh OUTPUT SECONDS [FILE.mkv] [WF-RECORDER ARGS...]
#     default file: out/rec-<HHMMSS>-<OUTPUT>.mkv
#     default encoding: libx264 ultrafast crf 12, yuv420p, VARIABLE frame rate:
#     one video frame per compositor frame that had damage, with the
#     compositor's timestamps (frame-accurate). Add -D to capture every
#     refresh even without damage, or -r 60 for constant frame rate.
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"
client_env

[[ $# -ge 2 ]] || die "usage: rec.sh OUTPUT SECONDS [FILE.mkv] [WF-RECORDER ARGS...]"
out="$1"; secs="$2"; shift 2
[[ $secs =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "SECONDS must be a number"
file=""
if [[ $# -gt 0 && $1 != -* ]]; then file="$1"; shift; fi
[[ -n $file ]] || file="$OUT/rec-$(date +%H%M%S)-$out.mkv"
log="$LOGS/rec-$(basename "$file").log"

# SIGINT makes wf-recorder finish the file properly.
env -i "${CLIENT_ENV[@]}" timeout -s INT -k 10 "$secs" \
  wf-recorder -o "$out" -f "$file" -c libx264 -p preset=ultrafast -p crf=12 -x yuv420p -y "$@" \
  > "$log" 2>&1 || true
[[ -s $file ]] || die "no recording produced, see $log"
echo "$file"
python3 -I "$TOOLS_SRC/framestats.py" "$file"
