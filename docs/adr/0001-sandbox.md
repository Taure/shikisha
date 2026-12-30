# 1. An agent's commands run in a box, and the operator may let them run unasked

Date: 2026-12-30

## Status

Proposed

## Context

Every call an agent makes outside reading comes to the operator: each edit,
each shell command, each fetch. On one morning of flows the operator was
asked 36 times in 90 minutes and allowed all 36. A question answered yes
every time guards nothing, and it costs the attention the flows were meant
to save.

The questions do not guard much even when read. Allowing `rebar3 ct` or a
`python3` heredoc lets the agent run any code as the user. A review of a
first design, which wrapped the agent's CLI in `bwrap`, found that on WSL
such code also reaches past a home-only sandbox: `cmd.exe` runs Windows
programs outside every namespace, `/var/run/docker.sock` is writable (the
user is in the `docker` group), the session bus is under `/run/user`, and
the shared network reaches servers on 127.0.0.1 that take no credential,
among them Windows `opencode` servers that run shell commands. The CLI also
needs the network and keeps state and a rotating credential in its own
directory, so a box around the CLI has to let all of that in.

## Decision

1. The box is around the commands, not the agent. pi runs as before; the
   gate, shikisha's extension that pi loads, replaces pi's `bash` tool with
   one that runs each command in `bwrap`. Only pi can be told this, so only
   pi gets a box. The other agents keep asking.

2. The box is built from an allow list (`shikisha_sandbox:args/1`):
   - the system read only: `/usr`, `/etc` and the links into `/usr`; no
     `/mnt`, `/run`, `/var` or `/home` beyond what follows;
   - in an empty home, read only: the toolchains (`mise`, `~/.local/bin`),
     git's settings and the rebar3 cache;
   - read and write: the session's directory and the git directories of its
     worktree, with `config`, `config.worktree` and `hooks` read only, so
     that nothing set there runs when the operator uses git outside;
   - its own namespaces of every kind (`--unshare-all`): no network, so no
     model, no server on 127.0.0.1, no exfiltration; a private `/tmp`; a new
     session; and it dies with the command.
   `WSL_INTEROP` is unset, and the daemon checks once that the box works
   and that the network and `/mnt` are not reachable from it. If `bwrap` is
   missing or the check fails, there is no box, and the gate asks for
   everything as before.

3. A command in the box has no network. A build fetches its dependencies
   before the author starts, outside the box, from the repository as it
   came from the remote: `rebar3 get-deps`, and for the test profile, where
   there is a `rebar.config`.

4. The operator may give a standing order: the gate runs `bash` in the box
   without asking, and edits inside the session's directory without asking,
   but for files that load by themselves in a later session (`.pi/`,
   `.claude/`, `.vibe/`, `.envrc`, `.mise.toml`, `.tool-versions`, `.git/`).
   It is set in the config file, per kind (`bash`, `edit`), off by default,
   and read from nowhere else. A read, write or edit outside the session's
   directory, and every other tool, still asks.

5. The daemon tells the gate the box and the order in pi's arguments, set
   when the CLI is spawned and worked out again on each restart; a reload
   of the config never widens a running session. The gate detects nothing
   by itself: without the argument it asks for everything. pi keeps the
   operator's own extensions (its model provider is one); an agent cannot
   add one, since `~/.pi` is outside both its directory and the box.

## Consequences

- The questions that remain are the ones worth reading: what leaves the
  box. The rest is reviewed where it already is, in the diff at the gate.
- A command that needs the network fails in the box; the agent has to say
  so, and the operator runs it or allows it outside.
- The git directory of the repository is writable from the box: another
  branch's refs could be moved. The daemon pushes only the flow's branch.
  A clone per flow would close this and is the next step.
- Untracked files are not in the diff. The gate of a build should show
  them; until it does, the edit rule above keeps the known ones asking.
- The rules "a driver never grants a request" and "only the operator
  answers" now read: only the operator answers, by hand or by a standing
  order in their config, and only for calls that stay in a box the daemon
  set up and checked.
- macOS and agents other than pi have no box; they ask as before.
