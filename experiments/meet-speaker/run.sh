#!/bin/sh
# Runs MeetSpeaker.app through LaunchServices, so macOS checks the app's own Accessibility
# permission instead of the terminal's. Output and logs go under out/ (git-ignored).
#   ./run.sh check
#   ./run.sh trace --guide          scripted session, writes out/<time>/trace.jsonl
#   ./run.sh watch --seconds 60     writes out/<time>/speakers.jsonl
set -eu
cd "$(dirname "$0")"
here="$(pwd)"
cmd="${1:-check}"; [ $# -gt 0 ] && shift
dir="$here/out/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$dir"
case "$cmd" in
  trace) set -- trace --out "$dir" "$@" ;;
  watch) set -- watch --out "$dir/speakers.jsonl" "$@" ;;
  *) set -- "$cmd" "$@" ;;
esac
open -W -n --stdout "$dir/stdout.log" --stderr "$dir/stderr.log" build.noindex/MeetSpeaker.app --args "$@"
cat "$dir/stdout.log" "$dir/stderr.log"
echo "output: $dir"
