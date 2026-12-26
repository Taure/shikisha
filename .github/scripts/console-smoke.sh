#!/bin/sh
# Drives the built console in a terminal of its own against the fake CLI:
# start, a session that asks for permission, allow, list from the shell,
# detach, stop. The suites cannot do this, they have no terminal.
#
# Needs tmux, and `rebar3 escriptize` to have run. Uses a private socket and a
# home of its own: on macOS the log is under the home, whatever XDG says.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
bin=$root/_build/default/bin/shikisha
dir=$(mktemp -d /tmp/shikisha-smoke.XXXXXX)
tmux="tmux -L shikisha-smoke-$$"
export SHIKISHA_SOCKET="$dir/run/sock"
export XDG_CACHE_HOME="$dir/cache"
export HOME="$dir/home"
mkdir -p "$HOME"
export SHIKISHA_CLAUDE="escript $root/test/shikisha_SUITE_data/fake_claude"

finish() {
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "--- the screen when it failed"
        $tmux capture-pane -p 2>/dev/null || true
        echo "--- the log of the daemon"
        find "$dir" -name shikisha.log -exec cat {} + 2>/dev/null || true
    fi
    $tmux kill-server 2>/dev/null || true
    "$bin" stop --forget >/dev/null 2>&1 || true
    rm -rf "$dir"
    exit "$status"
}
trap finish EXIT
# dash leaves the EXIT trap out when a signal ends the script.
trap 'exit 130' INT TERM HUP

# Waits until the screen shows the text, for at most twenty seconds.
shows() {
    tries=0
    until $tmux capture-pane -p | grep -q -- "$1"; do
        tries=$((tries + 1))
        if [ "$tries" -gt 100 ]; then
            echo "the screen never showed: $1"
            return 1
        fi
        sleep 0.2
    done
}

# The pane runs /bin/sh whatever the login shell is, and stays when the
# console is gone, so that a late failure still has a screen to show.
SHELL=/bin/sh $tmux new-session -d -x 110 -y 28 "'$bin'; echo \$? > '$dir/status'" \; \
    set-option -w remain-on-exit on
shows "0 sessions"

$tmux send-keys n Enter
shows "prompt"
$tmux send-keys -l perm
$tmux send-keys Enter
shows "1 waiting on you"
shows "a allow"

listed=$("$bin" ls)
echo "$listed" | grep -q "awaiting_permission" || {
    echo "ls did not list the waiting session: $listed"
    exit 1
}

# Out to the scrollback and back with Alt+a: the key that comes back is
# that and nothing else, so the request still waits.
$tmux send-keys o
shows "any key goes back"
$tmux send-keys -l "$(printf '\033a')"
shows "a allow"
"$bin" ls | grep -q "awaiting_permission" || {
    echo "the key that left the scrollback answered the request"
    exit 1
}

# Esc back from the scrollback, and the rest of a paste start long after
# it, as on a slow link: the paste is still text, so its `a` allows nothing.
$tmux send-keys o
shows "any key goes back"
$tmux send-keys Escape
shows "a allow"
sleep 0.3
$tmux send-keys -l "$(printf '[200~a\033[201~')"
sleep 0.3
"$bin" ls | grep -q "awaiting_permission" || {
    echo "a paste after the Esc from the scrollback answered the request"
    exit 1
}

# A long paste while the log is out comes in many reads and is dropped
# whole: the console still answers keys after it. What of it comes after
# the frame is back is a paste there, which the footer may say it ignored,
# so the frame is known by its header.
$tmux send-keys o
shows "any key goes back"
printf '%04000d' 0 > "$dir/paste"
$tmux load-buffer "$dir/paste" \; paste-buffer -p
shows "waiting on you"
"$bin" ls | grep -q "awaiting_permission" || {
    echo "the paste while the log was out answered the request"
    exit 1
}

# Esc that comes back from the scrollback is that key and nothing else:
# the search it would clear stays.
$tmux send-keys /
$tmux send-keys -l perm
$tmux send-keys Enter
shows "esc clears"
$tmux send-keys o
shows "any key goes back"
$tmux send-keys Escape
shows "a allow"
sleep 0.3
shows "esc clears"

# Esc alone, with nothing after it, is still the key.
$tmux send-keys '?'
shows "any key closes this"
$tmux send-keys Escape
shows "a allow"

# z gives the log the whole screen and says so; z again gives it back.
$tmux send-keys z
shows "· zoom"
$tmux send-keys z
shows "a allow"

# Alt+[ is an Esc and a [ once its wait runs out, and the key after it is
# a key, not the end of a sequence: it opens the help.
$tmux send-keys -l "$(printf '\033[')"
sleep 0.3
$tmux send-keys '?'
shows "any key closes this"
$tmux send-keys Escape
shows "a allow"

# The turn ends while the console shows the session, so it is read: idle,
# not your turn.
$tmux send-keys a
shows "1  idle"

$tmux send-keys q
tries=0
until [ -s "$dir/status" ]; do
    tries=$((tries + 1))
    [ "$tries" -le 100 ] || { echo "the console did not exit"; exit 1; }
    sleep 0.2
done
[ "$(cat "$dir/status")" = 0 ] || { echo "the console exited with $(cat "$dir/status")"; exit 1; }

"$bin" ls | grep -q "idle" || { echo "the session did not outlive the console"; exit 1; }

# Stopping keeps the session and its log; forgetting with no daemon running
# takes them all, and the saved flows with them.
"$bin" stop >/dev/null
tries=0
while [ -e "$SHIKISHA_SOCKET" ]; do
    tries=$((tries + 1))
    [ "$tries" -le 100 ] || { echo "the daemon did not stop"; exit 1; }
    sleep 0.2
done
[ -s "$SHIKISHA_SOCKET.logs/1" ] || { echo "the log of the session was not kept"; exit 1; }
echo '{"version":1,"flows":[]}' > "$SHIKISHA_SOCKET.flows"
"$bin" stop --forget | grep -q "forgotten" || { echo "nothing was forgotten"; exit 1; }
[ ! -e "$SHIKISHA_SOCKET.logs" ] || { echo "the logs outlived stop --forget"; exit 1; }
[ ! -e "$SHIKISHA_SOCKET.sessions" ] || { echo "the sessions outlived stop --forget"; exit 1; }
[ ! -e "$SHIKISHA_SOCKET.flows" ] || { echo "the flows outlived stop --forget"; exit 1; }
echo "console smoke test passed"
