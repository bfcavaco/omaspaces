#!/usr/bin/env bash
# T5 handover (design §11.2, R5; §9.4): the last frame the overview draws and the first plain
# frame after CLOSED must be the same picture, with and without a switch.
#
# Scene live-light (the live-like scene without the browser) plus a rule that makes the foot
# windows of NESTED-3's workspaces 35 (origin) and 34 (target) translucent (opacity 0.6, with
# Hyprland's blur behind them). Every client is frozen (SIGSTOP) except the per-workspace
# background layers, which slide for 300 ms on a workspace change like bfcavaco.background (the
# "test background layer"). framecap keeps the frames NESTED-3 commits; each capture is matched
# to the plugin's frame by its presentation time (the timing log's "presented t="), which gives
# its e, its state and whether the plugin drew it.
#
# Cases:
#   plain       open on 35 with Alt+Up, close with Alt+Up (no switch); RUNS runs
#   plain-long  the same with close_ms = 1500: the last overview frame is then at e = 1 within
#               1e-6 whatever the frame rate, so the picture itself is judged
#   switch      open on 35, Left (selects 34), Return: a close with a switch, the M1 cover
# Words: LO = the last overview frame (the last frame the plugin drew before CLOSED), PL = the
# first plain frame (the first frame after CLOSED; the plugin does not draw it), cover = a frame
# the plugin drew at e = 1 while holding a switched monitor (§9.4).
# Checks (max channel difference <= 2 over the whole output, terminals included; nothing is
# masked because nothing on NESTED-3 is live):
#   *-end        each run ends on the right workspace
#   *-handover   LO vs PL. In "plain" only LO frames at e >= 0.999995 count: an earlier LO frame
#                comes from the harness's low frame rate (at 60 Hz the last frame is within one
#                refresh of the end, e >= 0.999997); without one the line is RELATIVE. In
#                "switch" only PL frames rendered after the background's slide ended count.
#   *-first      PL vs the reference desktop of the target (taken before the runs with plain
#                workspace switches): no blurred overview behind the terminals in the first frame
#   *-after      a screenshot 0.6 s after CLOSED vs the same reference
#   switch-cover the cover frames vs the reference desktop of 34: what the cover shows is the
#                desktop that comes after it
#   switch-slide (RELATIVE) when the background layer got the Socket2 event of the switch and
#                when its 300 ms slide ended, against CLOSED: the cover is a fixed 300 + 30 ms
#                from the commit (§9.4), and the harness delivers Socket2 events late
#   *-blur       no nested pre-blur in any frame (draw lines: preblur_after == preblur_before),
#                and the state's nestedPreBlurs stays 0 (O19)
#   moved-board  workspace 13 (NESTED-1's block) moved to NESTED-2 is a tile of NESTED-2's board
#                only (§8.1, D9)
# framecap misses frames under load (here it catches every other one), so a run rarely catches
# both LO and PL. The scene is frozen, so frames compare across runs: each case runs until both
# kinds were caught (switch: a PL after the slide), at least RUNS and at most MAXRUNS runs
# (plain-long: at least RUNS/2). --quick: RUNS 4, MAXRUNS 10; --full: RUNS 10, MAXRUNS 24.
#   usage: t5_handover.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T5 "$@"
RUNS=4 MAXRUNS=10; [[ $MODE == full ]] && RUNS=10 MAXRUNS=24
MON=NESTED-3

extra=$(acc_extra t5 <<'LUA'
-- T5: the origin (35) and target (34) terminals of NESTED-3, translucent with blur behind.
hl.window_rule({ name = "t5-translucent", match = { class = "^live-web-3[45]$" }, opacity = "0.6 0.6" })
LUA
)
acc_scene live-light "$extra"
acc_load
mid=$(acc_monid "$MON")
[[ -n $mid ]] || acc_error "the plugin's dump has no monitor $MON"

goto() {  # WS: a plain switch (Hyprland's own slide), then wait for it and the background slide
  hc dispatch "hl.dsp.focus({ workspace = $1 })" > /dev/null
  sleep 1.0
}
goto 35
[[ $(acc_active_ws "$MON") == 35 ]] || acc_error "$MON does not show workspace 35"
ACC_FREEZE_EXCEPT="bg1 bg2 bg3" acc_freeze

# References: the desktops of 35 and 34 (screenshots; framecap gives the same pixels).
acc_shot "$MON" "$EV/ref-35.ppm" || acc_error "no screenshot"
sleep 0.5
acc_shot "$MON" "$EV/ref-35b.ppm" || acc_error "no screenshot"
d=$(acc_pixdiff "$EV/ref-35.ppm" "$EV/ref-35b.ppm" --threshold 0)
[[ $(acc_field over "$d") == 0 ]] || acc_error "the frozen desktop is not still: $d"
goto 34
acc_shot "$MON" "$EV/ref-34.ppm" || acc_error "no screenshot"
goto 35
acc_shot "$MON" "$EV/ref-35c.ppm" || acc_error "no screenshot"
d=$(acc_pixdiff "$EV/ref-35.ppm" "$EV/ref-35c.ppm" --threshold 0)
[[ $(acc_field over "$d") == 0 ]] || acc_error "switching to 34 and back changed the desktop of 35: $d"
rm -f "$EV/ref-35b.ppm" "$EV/ref-35c.ppm"
mkdir -p "$EV/fc-ref"
"$HS/run-client.sh" -f "$T/framecap" --output "$MON" --dir "$EV/fc-ref" --ring 2 --seconds 1 --log "$EV/fc-ref/cap.log" > /dev/null 2>&1
fref=$(awk 'NF >= 8 && $1 ~ /^[0-9]+$/ { f = $8 } END { print f }' "$EV/fc-ref/frames.tsv" 2>/dev/null)
if [[ -n $fref ]]; then
  d=$(acc_pixdiff "$EV/ref-35.ppm" "$EV/fc-ref/$fref")
  [[ $(acc_field max "$d") == 0 ]] || acc_error "framecap and the screenshot of the same still desktop differ: $d"
  rm -rf "$EV/fc-ref"
fi
nb0=$(acc_statejson | python3 -c 'import json,sys; print(json.loads(sys.stdin.readline()).get("nestedPreBlurs", "?"))')

COLS='case run end_ws lo_e lo_cap pl_cap pl_begin cover_caps caught frames close_fps nested_preblurs bg_ws_ms bg_slide_end closed'
tr ' ' '\t' <<< "$COLS" > "$EV/runs.tsv"
run_one() {  # case run
  local c=$1 r=$2 dir="$EV/cap-$1-$2" t0 t1 s
  mkdir -p "$dir"
  client cap "$T/framecap" --output "$MON" --dir "$dir" --ring 24 --log "$dir/cap.log"
  sleep 0.4
  t0=$(acc_now)
  kb alt+up > /dev/null 2>&1
  s=$(acc_waitstate OPEN 3)
  [[ $s == OPEN ]] || acc_error "$c run $r: the overview did not open (state $s)"
  sleep 0.4
  if [[ $c == switch ]]; then
    kb Left 80 Return > /dev/null 2>&1
  else
    kb alt+up > /dev/null 2>&1
  fi
  s=$(acc_waitstate CLOSED 4)
  [[ $s == CLOSED ]] || acc_error "$c run $r: the overview did not close (state $s)"
  sleep 0.25
  t1=$(acc_now)
  kill -USR1 "$(client_pid cap)" 2> /dev/null
  for _ in $(seq 100); do [[ -s $dir/frames.tsv ]] && ! pgrep -f -- "--dir $dir" > /dev/null && break; sleep 0.1; done
  client_stop cap
  sleep 0.35
  acc_shot "$MON" "$dir/after.ppm" || rm -f "$dir/after.ppm"
  acc_tl_since "$t0" "$t1" > "$dir/tl.log"
  python3 -I - "$dir" "$mid" "$c" "$r" "$(acc_active_ws "$MON")" "$LOGS/layer-bg3.log" "$t0" >> "$EV/runs.tsv" <<'PY'
import os, sys
d, mid, case, run, endws, bglog, t0 = sys.argv[1:8]
t0 = int(t0)
frames, cur, closed_t, closing_t, commit_t, nested = [], None, None, None, None, 0
for line in open(os.path.join(d, "tl.log")):
    p = line.split()
    if len(p) < 2 or not p[0].isdigit():
        continue
    t, ev = int(p[0]), p[1]
    kv = dict(x.split("=", 1) for x in p[2:] if "=" in x)
    if ev == "state" and kv.get("to") == "CLOSED":
        closed_t = t
    if ev == "state" and kv.get("to") == "CLOSING":
        closing_t = t
    if ev == "commit":
        commit_t = t
    if ev == "draw":
        try:
            if int(kv.get("preblur_after", 0)) > int(kv.get("preblur_before", 0)):
                nested += 1
        except ValueError:
            pass
    if kv.get("mon") != mid:
        continue
    if ev == "begin":
        cur = {"begin": t, "e": float(kv.get("e", "nan")), "state": kv.get("state"), "drawn": 0}
    elif ev == "draw" and cur is not None:
        cur["drawn"] += 1
    elif ev == "presented" and cur is not None:
        cur["pres"] = int(kv.get("t", t))
        frames.append(cur)
        cur = None
caps = []
tsv = os.path.join(d, "frames.tsv")
if os.path.exists(tsv):
    for line in open(tsv):
        p = line.split()
        if len(p) >= 8 and p[0].isdigit():
            caps.append((int(p[1]), p[7]))
def cap_of(f):
    if f is None:
        return "-"
    best = min(caps, key=lambda c: abs(c[0] - f["pres"]), default=None)
    return best[1] if best and abs(best[0] - f["pres"]) < 2_000_000 else "-"
lo = pl = None
covers = []
if closed_t:
    ov = [f for f in frames if f["drawn"] and f["begin"] < closed_t]
    pls = [f for f in frames if not f["drawn"] and f["begin"] > closed_t]
    lo = ov[-1] if ov else None
    pl = pls[0] if pls else None
    if commit_t:
        covers = [f for f in ov if f["begin"] > commit_t and f["e"] >= 0.999995]
cover_caps = [cap_of(f) for f in covers if cap_of(f) != "-" and f is not lo][-1:]
caught = sum(1 for f in frames if cap_of(f) != "-")
fps = "-"
if closing_t and closed_t and closed_t > closing_t:
    n = sum(1 for f in frames if closing_t <= f["begin"] < closed_t)
    fps = "%.1f" % (n / ((closed_t - closing_t) / 1e9))
# The background layer: when it heard of the switch (ms after the commit) and its slide's end.
bg_ws = bg_end = "-"
try:
    lines = [l.split() for l in open(bglog)]
    ws = [int(p[0]) for p in lines if len(p) > 1 and p[1] == "s2" and int(p[0]) > (commit_t or t0)]
    ws = ws or [int(p[0]) for p in lines if len(p) > 1 and p[1] == "ws" and int(p[0]) > t0]
    ends = [int(p[0]) for p in lines if len(p) > 1 and p[1] == "slide_end" and int(p[0]) > t0]
    if commit_t and ws:
        bg_ws = "%.1f" % ((ws[0] - commit_t) / 1e6)
    if ends:
        bg_end = str(ends[0])
except OSError:
    pass
row = [case, run, endws, "%.6f" % lo["e"] if lo else "-", cap_of(lo), cap_of(pl), str(pl["begin"]) if pl else "-",
       ",".join(cover_caps) or "-", str(caught), str(len(frames)), fps, str(nested), bg_ws, bg_end, str(closed_t or "-")]
print("\t".join(row))
PY
  # Keep only the frames the checks use (each is 14.7 MB).
  local keep
  keep=$(tail -n1 "$EV/runs.tsv" | awk -F'\t' '{ gsub(",", " ", $8); print $5 " " $6 " " $8 }')
  for f in "$dir"/frame-*.ppm; do
    [[ -e $f ]] || continue
    [[ " $keep " == *" $(basename "$f") "* ]] || rm -f "$f"
  done
  if [[ $c == switch ]]; then goto 35; fi
  return 0
}
have_both() {  # case: a LO (or cover) frame and a usable PL frame (switch: after the slide) were caught
  awk -F'\t' -v c="$1" 'NR > 1 && $1 == c {
      if ($5 != "-" || $8 != "-") a = 1
      if ($6 != "-" && (c != "switch" || ($14 != "-" && $7 != "-" && $14 + 0 < $7 + 0))) b = 1
    } END { exit !(a && b) }' "$EV/runs.tsv"
}
for c in plain plain-long switch; do
  n=$RUNS; [[ $c == plain-long ]] && n=$(( (RUNS + 1) / 2 ))
  [[ $c == plain-long ]] && acc_opt close_ms 1500
  r=0
  while (( r < n )) || { ! have_both "$c" && (( r < MAXRUNS )); }; do
    r=$((r + 1))
    run_one "$c" "$r"
  done
  [[ $c == plain-long ]] && acc_opt close_ms 220
done

# Verdicts.
diffall() {  # NAME "A..." "B..." : worst pixdiff over all pairs; prints "max|detail"; keeps the worst diff image
  local name=$1 a b line m wmax=-1 worst="" wa="" wb=""
  read -ra A <<< "$2"; read -ra B <<< "$3"
  for a in "${A[@]}"; do
    for b in "${B[@]}"; do
      line=$(acc_pixdiff "$a" "$b") || true
      m=$(acc_field max "$line"); [[ -n $m ]] || continue
      if (( m > wmax )); then wmax=$m wa=$a wb=$b; worst="${a#"$EV"/} vs ${b#"$EV"/}: $line"; fi
    done
  done
  (( wmax > 2 )) && acc_pixdiff "$wa" "$wb" --diff "$EV/$name-diff.ppm" > /dev/null
  echo "$wmax|$worst"
}
verdict() {  # NAME "A..." "B..." what
  local res max detail
  res=$(diffall "$1" "$2" "$3"); max=${res%%|*}; detail=${res#*|}
  acc_check "$1" "$([[ $max -le 2 ]]; echo $?)" "$4: worst max=$max ($detail)"
}
for c in plain plain-long switch; do
  ref="$EV/ref-35.ppm" want=35
  [[ $c == switch ]] && ref="$EV/ref-34.ppm" want=34
  lo_ok=() lo_e_all=() pl=() pl_after_slide=() covers=() afters=() ends_ok=0 nested=0 n=0 fps=() slide=()
  while IFS=$'\t' read -r cc r endws lo_e lo_cap pl_cap pl_begin cover_caps _ _ cfps nb bg_ws bg_end closed; do
    [[ $cc == "$c" ]] || continue
    n=$((n + 1))
    [[ $endws == "$want" ]] && ends_ok=$((ends_ok + 1))
    fps+=("$cfps"); nested=$((nested + nb))
    [[ -f $EV/cap-$c-$r/after.ppm ]] && afters+=("$EV/cap-$c-$r/after.ppm")
    if [[ $lo_cap != - ]]; then
      lo_e_all+=("$lo_e")
      python3 -c "import sys; sys.exit(0 if float('$lo_e') >= 0.999995 else 1)" && lo_ok+=("$EV/cap-$c-$r/$lo_cap")
    fi
    if [[ $pl_cap != - ]]; then
      pl+=("$EV/cap-$c-$r/$pl_cap")
      if [[ $c != switch ]] || [[ $bg_end != - && $pl_begin != - && $bg_end -lt $pl_begin ]]; then
        pl_after_slide+=("$EV/cap-$c-$r/$pl_cap")
      fi
    fi
    if [[ $cover_caps != - ]]; then
      IFS=, read -ra cv <<< "$cover_caps"
      for f in "${cv[@]}"; do covers+=("$EV/cap-$c-$r/$f"); done
    fi
    if [[ $c == switch && $bg_end != - && $closed != - ]]; then
      slide+=("ws+${bg_ws}ms/end$(python3 -c "print('%+.1f' % (($bg_end - $closed) / 1e6))")ms")
    fi
  done < "$EV/runs.tsv"
  acc_check "$c-end" "$([[ $ends_ok == "$n" ]]; echo $?)" "$ends_ok/$n runs end on workspace $want of $MON; NESTED-3 frames per second during the close: ${fps[*]}"
  # handover
  los=("${lo_ok[@]}")
  [[ $c == switch ]] && los=("${lo_ok[@]}" "${covers[@]}")
  pls=("${pl_after_slide[@]}")
  if (( ${#los[@]} == 0 || ${#pls[@]} == 0 )); then
    why="caught ${#lo_e_all[@]} LO frames (e: ${lo_e_all[*]:-none}), ${#lo_ok[@]} of them at e >= 0.999995, ${#covers[@]} cover frames and ${#pls[@]} usable PL frames (${#pl[@]} caught) in $n runs"
    if [[ $c == plain && ${#pls[@]} -gt 0 ]]; then
      acc_rel "$c-handover" "no LO frame at e = 1 was caught: $why (the harness draws the close at ${fps[*]} fps; at 60 Hz the last frame is within one refresh of the end); plain-long judges the picture"
    elif [[ $c == switch && ${#los[@]} -gt 0 && ${#pl[@]} -gt 0 ]]; then
      res=$(diffall "$c-handover-midslide" "${los[*]}" "${pl[*]}")
      acc_rel "$c-handover" "no PL frame was rendered after the background's slide ended: $why; LO vs the PL frames caught mid-slide: worst max=${res%%|*} (${res#*|}); see switch-slide"
    else
      acc_fail "$c-handover" "no evidence: $why (framecap misses frames under load)"
    fi
  else
    verdict "$c-handover" "${los[*]}" "${pls[*]}" "LO vs PL, ${#los[@]}x${#pls[@]} pairs from $n runs (LO e: ${lo_e_all[*]})"
  fi
  if (( ${#pl[@]} )); then
    if [[ $c == switch ]]; then
      if (( ${#pl_after_slide[@]} )); then
        verdict "$c-first" "$ref" "${pl_after_slide[*]}" "PL frames rendered after the background's slide ended vs the desktop of $want (${#pl_after_slide[@]} of ${#pl[@]})"
      else
        res=$(diffall "$c-first-midslide" "$ref" "${pl[*]}")
        acc_rel "$c-first" "no PL frame was rendered after the background's slide ended; the ${#pl[@]} caught mid-slide vs the desktop of $want: worst max=${res%%|*} (${res#*|}); see switch-slide"
      fi
    else
      verdict "$c-first" "$ref" "${pl[*]}" "PL frames vs the desktop of $want"
    fi
  else
    acc_fail "$c-first" "no PL frame caught in $n runs"
  fi
  if (( ${#afters[@]} )); then
    verdict "$c-after" "$ref" "${afters[*]}" "${#afters[@]} screenshots 0.6 s after CLOSED vs the desktop of $want"
  else
    acc_fail "$c-after" "no screenshot after CLOSED"
  fi
  acc_check "$c-blur" "$([[ $nested == 0 ]]; echo $?)" "nested pre-blurs in the draw lines of $n runs: $nested"
  if [[ $c == switch ]]; then
    if (( ${#covers[@]} )); then
      verdict switch-cover "$ref" "${covers[*]}" "${#covers[@]} cover frames (e = 1, held after the commit) vs the desktop of 34"
    else
      acc_fail switch-cover "no cover frame caught in $n runs"
    fi
    acc_rel switch-slide "per run, when the background layer got the switch after the commit and when its slide ended against CLOSED (+: after): ${slide[*]:-none}; the cover holds 330 ms from the commit"
  fi
done
nb1=$(acc_statejson | python3 -c 'import json,sys; print(json.loads(sys.stdin.readline()).get("nestedPreBlurs", "?"))')
acc_check state-nested-preblurs "$([[ $nb0 == 0 && $nb1 == 0 ]]; echo $?)" "the state's nestedPreBlurs: $nb0 before the runs, $nb1 after"
caught=$(awk -F'\t' 'NR > 1 { c += $9; f += $10 } END { printf "%d of %d", c, f }' "$EV/runs.tsv")
acc_log "framecap caught $caught frames of $MON (all runs)"

# The moved workspace: 13 lives in NESTED-1's block; moved to NESTED-2 it must be a tile there only.
acc_thaw
hc dispatch 'hl.dsp.workspace.move({ workspace = "13", monitor = "NESTED-2" })' > /dev/null
sleep 0.8
hc dispatch 'hl.dsp.focus({ workspace = 35 })' > /dev/null
sleep 0.4
onmon=$(hc -j workspaces | python3 -c 'import json,sys
for w in json.load(sys.stdin):
    if w.get("id") == 13: print(w.get("monitor"))')
hc omaspaces open > /dev/null
acc_waitstate OPEN 3 > /dev/null
acc_dump > "$EV/dump-moved.txt"
hc omaspaces close > /dev/null
acc_waitstate CLOSED 3 > /dev/null
boards=$(python3 -I - "$EV/dump-moved.txt" <<'PY'
import re, sys
cur, where = None, []
for line in open(sys.argv[1]):
    m = re.match(r"monitor id=\d+ name=(\S+)", line)
    if m:
        cur = m.group(1)
    m = re.match(r"\s+tile index=\d+ ws=(-?\d+) ", line)
    if m and m.group(1) == "13":
        where.append(cur)
print(",".join(where) or "none")
PY
)
acc_check moved-board "$([[ $onmon == NESTED-2 && $boards == NESTED-2 ]]; echo $?)" "workspace 13 moved to $onmon; its tiles are on the boards of: $boards"

acc_health health
acc_done
