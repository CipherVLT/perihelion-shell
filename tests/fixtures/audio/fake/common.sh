# shellcheck shell=sh disable=SC2034  # fx is for the tools that source this
# Sourced by the stand-in audio tools: where the fixtures are, and one log
# line per call ("tool arg arg ...", each argument quoted) in
# $FAKE_AUDIO_LOG, so a test can see what Settings ran and when.
fx=$(dirname "$0")/..
log() {
    [ -n "${FAKE_AUDIO_LOG:-}" ] || return 0
    line="$(date +%s.%N) $(basename "$0")"
    for a in "$@"; do line="$line '$a'"; done
    printf '%s\n' "$line" >> "$FAKE_AUDIO_LOG"
}
log "$@"
