#!/bin/bash
# Controlled experiment: which kind of HID traffic corrupts playback on the
# Arctis 7+?
#
# Run this while listening to music on the headset. After each phase note
# whether the audio glitched (echo / overlapping sounds / dropouts). If the
# audio breaks, power-cycle the headset (hold the power button ~2 s to turn
# it off, then back on) and continue with the next phase.
#
# Phases:
#   1  EQ "bass" write, live only          — music playing
#   2  EQ "flat" write, live only          — music playing
#   3  EQ "bass" write, live only          — music PAUSED (resume right after)
#   4  sidetone write, live only           — music playing
#   5  EQ "flat" write WITH flash save      — music playing
#   6  plain status read                   — music playing
set -euo pipefail
cd "$(dirname "$0")/.."
SS=sscore/target/release/sscore

banner() {
    echo ""
    echo "──────────────────────────────────────────────"
    echo "  $1"
    echo "──────────────────────────────────────────────"
}

banner "SETUP"
echo "1) Power-cycle the headset (off, then on)."
echo "2) Start music and make sure it sounds CLEAN."
echo "3) Keep the volume at your usual level."
echo ""
echo "Press Enter to start phase 1..."
read -r

banner "PHASE 1 — EQ 'bass' LIVE write (no save) — music PLAYING"
"$SS" eq --preset bass
echo "listen for ~8 seconds... (audio broken? note PHASE 1, power-cycle, continue)"
sleep 8

banner "PHASE 2 — EQ 'flat' LIVE write (no save) — music PLAYING"
"$SS" eq --preset flat
sleep 8

banner "PHASE 3 — EQ 'bass' LIVE write — music PAUSED"
echo "PAUSE the music now, then press Enter..."
read -r
"$SS" eq --preset bass
echo "RESUME the music now and listen ~8 s (broken? note PHASE 3)"
sleep 8

banner "PHASE 4 — sidetone LIVE write (no save) — music PLAYING"
"$SS" sidetone 2
sleep 8

banner "PHASE 5 — EQ 'flat' write WITH flash save — music PLAYING"
"$SS" eq --preset flat --save
sleep 8

banner "PHASE 6 — plain status read — music PLAYING"
"$SS" status > /dev/null
sleep 8

banner "DONE"
echo "Report which phases (1-6) corrupted the audio."
echo "Hint: only phase 5 writes to flash; phases 1-4 are live-only writes;"
echo "phase 6 only reads."
