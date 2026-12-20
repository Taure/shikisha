Drive the console in a private tmux server and show the screen.

The console attaches to a daemon. Always give it a private socket here, or it
attaches to the user's real daemon and their live sessions.

1. `rebar3 as try escriptize`. The `try` profile keeps the build away from
   `_build/default/bin/shikisha`, which a running console may have come from.
2. Start it against the fake CLI:
   `tmux -L shikisha-try new-session -d -x 110 -y 28 "env SHIKISHA_SOCKET=/tmp/shikisha-try/run/sock XDG_CACHE_HOME=/tmp/shikisha-try/cache SHIKISHA_CLAUDE='escript $PWD/test/shikisha_SUITE_data/fake_claude' _build/try/bin/shikisha"`
3. Send keys with `tmux -L shikisha-try send-keys`, read the screen with
   `tmux -L shikisha-try capture-pane -p`. The fake reacts to the prompts
   `perm`, `two`, `long`, `plan`, `slow`, `crash`, `noise` and `big`; anything else is
   echoed.
4. `q` detaches and leaves the sessions running. Start the same command in a
   second tmux window to attach again or to try two consoles at once.
5. When done, stop the daemon with the same `SHIKISHA_SOCKET`:
   `env SHIKISHA_SOCKET=/tmp/shikisha-try/run/sock _build/try/bin/shikisha stop`,
   then `tmux -L shikisha-try kill-server` and `rm -rf /tmp/shikisha-try`.
