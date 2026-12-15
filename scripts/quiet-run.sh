#!/bin/bash
# Runs a command with the Mac's sound output muted, and puts the sound back
# exactly as it was afterwards, whatever happens to the command (it fails,
# it is interrupted, it crashes).
#
#   scripts/quiet-run.sh <command> [arguments...]
#
# For running a real SuperSonic session where no sound is wanted:
#   scripts/quiet-run.sh .build/debug/SuperSonic --smoke --real 15
#
# Only the "muted" switch is touched, never the volume. If the output was
# already muted it stays muted afterwards: this script never unmutes
# something it did not mute itself.
set -u

if [ $# -eq 0 ]; then
    echo "usage: scripts/quiet-run.sh <command> [arguments...]" >&2
    exit 2
fi

was_muted="$(osascript -e 'output muted of (get volume settings)' 2>/dev/null)"
if [ "$was_muted" != "true" ] && [ "$was_muted" != "false" ]; then
    echo "quiet-run: could not read whether the sound output is muted; not running the command." >&2
    exit 1
fi

restore() {
    # Put back only what was changed here.
    if [ "$was_muted" = "false" ]; then
        osascript -e 'set volume without output muted' > /dev/null 2>&1
    fi
    echo "quiet-run: sound output muted is now: $(osascript -e 'output muted of (get volume settings)' 2>/dev/null) (it was: $was_muted before the run)" >&2
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

osascript -e 'set volume with output muted' > /dev/null
now_muted="$(osascript -e 'output muted of (get volume settings)' 2>/dev/null)"
if [ "$now_muted" != "true" ]; then
    echo "quiet-run: the sound output could not be muted; not running the command." >&2
    exit 1
fi
echo "quiet-run: sound output muted for the run (it was: $was_muted)" >&2

"$@"
status=$?
exit $status
