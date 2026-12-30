#!/bin/bash
# Play whole forts without a window, without sound and as fast as the machine allows.
#
#   tools/headless.sh new 1 [PRESET]     copy the game, generate a world, embark, build
#   tools/headless.sh load 1 SAVEDIR     the same, on a copy of an existing fortress save
#   tools/headless.sh watch 1            one line of vital signs now, and the last few
#   tools/headless.sh cmd 1 COMMAND ...  any DFHack command in that game
#   tools/headless.sh sync 1             copy the project's scripts into the running game
#   tools/headless.sh restart 1          save, stop, and go on with the current scripts
#   tools/headless.sh stop 1|all         stop it; the copy stays for another look
#
# The number (1-9) keeps games apart. Each one plays in its own copy under $ANTFARM_LAB, never
# in game/, so nothing here can touch the live fort. Expect 1 GB of memory and most of one
# processor core per game, and 300-1200 frames a second. The bot's timers follow the calendar
# of the game, not the clock on the wall: see headless/simclock.lua.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
LAB="${ANTFARM_LAB:-${TMPDIR:-/tmp}/antfarm-lab-$UID}"

usage() { sed -n '2,18s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; exit 2; }
die() { echo "headless: $*" >&2; exit 1; }
[ $# -ge 2 ] || usage
verb="$1"; n="$2"; shift 2
[[ "$n" =~ ^[1-9]$ || ( "$verb" == stop && "$n" == all ) ]] || die "a game is a number from 1 to 9"

SIM="$LAB/sim$n"
export DFHACK_PORT="51${n:0:1}0" DISPLAY=":9${n:0:1}" SDL_AUDIODRIVER=dummy
unset WAYLAND_DISPLAY

dfh() { ( cd "$SIM" && timeout "${T:-20}" ./dfhack-run "$@" 2>&1 | sed -r 's/\x1b\[[0-9;]*[a-zA-Z]//g' ); }
playing() { [ -e "$SIM/pids" ] && kill -0 "$(cut -d' ' -f1 "$SIM/pids")" 2>/dev/null; }

copy_scripts() {
    rsync -a "$REPO/game/hack/scripts/" "$SIM/hack/scripts/"
    rsync -a "$REPO/game/blueprints/" "$SIM/blueprints/"
    rsync -a "$REPO/game/dfhack-config/init/" "$SIM/dfhack-config/init/"
    cp "$HERE"/headless/*.lua "$SIM/hack/scripts/"
}

prepare() {
    playing && die "game $n is playing; stop it first"
    mkdir -p "$SIM"
    rsync -a --delete --exclude 'data/save/*' --exclude 'antfarm_*.json*' --exclude 'antfarm_cmd/*' \
          --exclude '*.log' --exclude 'region*-*' "$REPO/game/" "$SIM/"
    sed -i 's/\[FPS_CAP:[0-9]*\]/[FPS_CAP:0]/; s/\[G_FPS_CAP:[0-9]*\]/[G_FPS_CAP:10]/' "$SIM/data/init/init.txt"
    sed -i '1i simclock' "$SIM/dfhack.init"
    mkdir -p "$SIM/antfarm_cmd"
    rm -rf "$SIM/data/save"; mkdir -p "$SIM/data/save"
    copy_scripts
}

# play [SAVE]: everything runs in the background and ends together with the game.
play() {
    local save="${1:-}"
    rm -f "$SIM/antfarm_state.json" "$SIM"/antfarm_cmd/*
    (
        cd "$SIM" || exit 1
        Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp >/dev/null 2>&1 & screen=$!
        sleep 1
        nice -n 12 ./dfhack ${save:++load-save "$save"} >stdout.log 2>stderr.log </dev/null & game=$!
        nice -n 12 "$REPO/.venv/bin/python" "$HERE/headless/director.py" "$SIM" >/dev/null 2>&1 & director=$!
        echo "$BASHPID $screen $game $director" > pids
        trap 'pkill -P $game; kill $game $director $screen 2>/dev/null; rm -f pids; exit' TERM INT
        while kill -0 $game 2>/dev/null; do
            line="$(T=30 dfh vitals | grep '^date=')"
            echo "$(date +%T) ${line:-no answer}" >> vitals.log
            sleep 8 & wait $!
        done
        echo "$(date +%T) the game ended" >> vitals.log
        kill $director $screen 2>/dev/null; rm -f pids
    ) >/dev/null 2>&1 &
    local ready='print("up")'
    [ -n "$save" ] && ready='print(dfhack.isMapLoaded() and "up")'
    for _ in $(seq 90); do
        dfh lua "$ready" | grep -q '^up' && break
        sleep 1
    done
    # The DFHack console answers before dfhack.init is through, and that may miss it.
    dfh simclock >/dev/null
    if [ -z "$save" ]; then dfh antfarm_autostart go; fi
}

halt() {
    playing || { echo "headless: game $n is not running"; return 0; }
    local shell game child
    read -r shell _ game _ < "$SIM/pids"
    child="$(pgrep -P "$game")"         # ./dfhack is a script; this is the game itself
    kill "$shell"
    for _ in $(seq 40); do
        kill -0 "$shell" $child 2>/dev/null || return 0
        sleep .5
    done
    echo "headless: game $n does not answer; killing process $child" >&2
    kill -9 $child
    sleep 1
}

case "$verb" in
new)
    prepare
    Xvfb "$DISPLAY" -screen 0 800x600x24 -nolisten tcp >/dev/null 2>&1 & screen=$!
    sleep 1
    # Generation rejects a world now and then, and leaves nothing behind.
    for _ in 1 2 3; do
        ( cd "$SIM" && nice -n 12 timeout 200 ./df -gen 1 RANDOM "${1:-TOLKIEN_EPIC_MEDIUM}" >worldgen.log 2>&1 )
        [ -d "$SIM/data/save/region1" ] && break
    done
    kill $screen
    [ -d "$SIM/data/save/region1" ] || die "no world came out; see $SIM/worldgen.log"
    : > "$SIM/vitals.log"
    play ;;
load)
    [ -e "${1:-}/world.sav" ] || die "no fortress save in '${1:-}'"
    src="$(cd "$1" && pwd)"
    prepare
    cp -r "$src" "$SIM/data/save/region1"
    : > "$SIM/vitals.log"
    play region1 ;;
watch)
    tail -n 5 "$SIM/vitals.log" 2>/dev/null
    playing && dfh vitals ;;
cmd) dfh "$@" ;;
sync) copy_scripts ;;
restart)
    playing || die "game $n is not running"
    stamp="$(find "$SIM/data/save" -name 'world.sav' -printf '%T@\n' | sort -n | tail -1)"
    dfh quicksave >/dev/null
    for _ in $(seq 60); do
        now="$(find "$SIM/data/save" -name 'world.sav' -printf '%T@\n' | sort -n | tail -1)"
        [ -n "$now" ] && [ "$now" != "$stamp" ] && break
        sleep .5
    done
    [ -n "${now:-}" ] && [ "$now" != "$stamp" ] || die "the game did not save; it plays on"
    sleep 2
    save="$(find "$SIM/data/save" -name 'world.sav' -printf '%T@ %h\n' | sort -n | tail -1 | cut -d' ' -f2-)"
    halt; copy_scripts; play "$(basename "$save")" ;;
stop)
    if [ "$n" = all ]; then
        for d in "$LAB"/sim[1-9]; do n="${d##*sim}"; SIM="$d"; playing && halt; done
    else halt; fi ;;
*) usage ;;
esac
