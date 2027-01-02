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
   gate, shikisha's extension that pi loads, replaces pi's `bash`, `write`
   and `edit` tools with ones that run in `bwrap`: each command, and each
   file a write or an edit reads or writes. Only pi can be told this, so
   only pi gets a box. The other agents keep asking.

2. The box is built from an allow list (`shikisha_sandbox:args/1`):
   - the system read only: `/usr`, `/etc` and the links into `/usr`; no
     `/mnt`, `/run`, `/var` or `/home` beyond what follows;
   - in an empty home, read only: the toolchains (`mise`, `~/.local/bin`),
     git's settings and the rebar3 cache;
   - read and write: the session's directory, which must be the top of a
     repository with no other repository under it (outside `_build`,
     `deps` and `node_modules`), but for the files in it that load by
     themselves (point 4), read only where they exist;
   - the repository read only whole, a checkout's `.git` and a worktree's
     repository alike: no object, ref, setting or hook is written from the
     box. git trusts a loose object whose content does not match its name,
     so a box that wrote the shared objects could change what the next flow
     checks out, and `rebar3 get-deps` would run it outside the box. The
     flow commits instead (point 8);
   - its own namespaces of every kind (`--unshare-all`): no network, so no
     model, no server on 127.0.0.1, no exfiltration; a private `/tmp`; a new
     session; and it dies with the command;
   - none of the daemon's environment but `PATH`, `HOME`, `LANG`, `LC_ALL`,
     `TERM` and `USER` (`--clearenv`).

   `bwrap` reads each source again for every command and follows links,
   so a source the box can write is mounted only if it was there when the
   box was worked out, a file or a directory and not a link, and never with
   `-try`: in the box it is a mount point and cannot be moved. A name that
   was missing is not mounted, so a link planted there is never followed.

   Paths are read with every link followed. A worktree's git directories
   are taken only when its `.git` file, its own git directory and the
   repository agree with one another, and a box never writes `/`, the home
   directory or above it, a toolchain it reads, or anything holding the
   daemon's socket, the gate, `~/.pi`, shikisha's config or the user's
   runtime directory, since a unix socket answers through any mount
   (`shikisha_sandbox:safe/1`):
   a session cannot point its next box anywhere wider. The daemon checks
   each box before it is given, that the network, `/mnt`, `/run/user`, the
   daemon's socket and `WSL_INTEROP` are not reachable from it. If `bwrap` is missing, a path is
   unsafe or the check fails, there is no box, and the gate asks for
   everything as before.

3. A command in the box has no network. A build fetches its dependencies
   before the author starts, outside the box, from the repository as it
   came from the remote: `rebar3 get-deps`, and for the test profile, where
   there is a `rebar.config`.

4. The operator may give a standing order: the gate runs `bash` in the box
   without asking, and edits inside the session's directory without asking,
   but for files that load by themselves in a later session or another tool
   (`.pi/`, `.claude/`, `.vibe/`, `.opencode/`, `.envrc`, `.mise.toml`,
   `mise.toml`, `.tool-versions`, `.mcp.json`, `opencode.json`,
   `rebar.config.script`, `_build/`, `.git/`). It is set in the config file,
   per kind (`bash`, `edit`), off by default, and read from nowhere else. A
   read, write or edit outside the session's directory, and every other
   tool, still asks. An edit the operator allows still runs in the box, so
   the files that load by themselves are the operator's to change.

5. The daemon tells the gate the box and the order in pi's arguments, set
   when the CLI is spawned and worked out again on each restart; a reload
   of the config never widens a running session. The gate detects nothing
   by itself: without the argument it asks for everything, and so it does
   when `bash`, `write` or `edit` is not its own (pi refuses a second
   extension that registers one; the gate checks as well). The three run
   one at a time, so that no command changes the directory while another
   call is checked. pi keeps the operator's own extensions (its model
   provider is one); an agent cannot add one, since `~/.pi` is outside both
   its directory and the box.

6. The daemon's own git ignores replace refs, hooks and an fsmonitor
   (`--no-replace-objects`, `core.hooksPath=/dev/null`,
   `core.fsmonitor=false`) whatever a repository says. The diff at the gate
   is of two commits, the base and the `HEAD` it was made at, never of the
   worktree, and is text whatever a `.gitattributes` says (`--text
   --no-textconv`). The flow keeps that commit and pushes a flow's branch
   only when `HEAD` and the branch are still it, no tracked file differs
   and the index matches it, a gitlink included: what is pushed is what the
   gate showed. Where no diff could be made or written, approve is refused.
   `gh` runs from `/` with `--repo`, so it runs no git in the worktree.

7. The gate reads a path as pi does: a `file:` URL is the path it names,
   so the gate does not count one as inside the directory and it asks.

8. The flow commits, not the author. When an author's step of a build or a
   task ends, the daemon commits everything git does not ignore in the
   worktree, with the title of the author's report, hooks off
   (`shikisha_flow_git:commit/2`). Authors are told not to commit or push.
   A commit that fails stops the flow at a `commit_failed` gate, where
   approve is refused, and takes the index back to `HEAD`, its lock
   removed. A worktree that holds another repository is never committed:
   to see whether a gitlink is dirty, git runs in it with that repository's
   own settings, a filter among them, so the daemon keeps every gitlink out
   of the index and its `diff` and `status` ignore submodules. A send-back of an open
   pull request comes to the gate with its diff, and the daemon pushes it
   only on approve.

## Consequences

- The questions that remain are the ones worth reading: what leaves the
  box. The rest is reviewed where it already is, in the diff at the gate.
- A command that needs the network fails in the box; the agent has to say
  so, and the operator runs it or allows it outside.
- An author makes one commit a step, written by the daemon; it cannot
  split its work into commits, branch or stash in the box. The pull
  request is squashed, so little is lost.
- New files are committed with the rest and so are in the diff. Ignored
  files are not; the box keeps the known files that load by themselves
  read only, and the gate of a build should list the ignored ones.
- The rules "a driver never grants a request" and "only the operator
  answers" now read: only the operator answers, by hand or by a standing
  order in their config, and only for calls that stay in a box the daemon
  set up and checked.
- macOS and agents other than pi have no box; they ask as before, except a
  Vibe reviewer, which starts in smart-approve (amendment below).
- The daemon writes nothing where a box writes. The gate's diff, `pr.md`,
  the checks, the event log and the spec and plan an author is given are
  in the flow's own directory under shikisha's data directory, which the
  box mounts read only, after checking that its path has no link, lies
  under that data directory and neither holds nor is held by the box's
  own directory. What an author writes is read without following a link,
  from a directory whose path has no link in it, and kept there as read,
  so a file changed or replaced afterwards forges nothing. The directory
  the agents write in is made part by part, never through a link. A flow
  saved by an older daemon gets a directory of its own when it resumes,
  and shows and pushes nothing until a round makes them again. The data
  directory is guarded: no box writes it.

## Amendment, 2027-01-02: a Vibe reviewer runs in smart-approve

A reviewer now starts in smart-approve rather than ask, and may be configured
to it explicitly. Smart Approve is a classifier: it runs the calls it judges
safe and still asks on risky or uncertain ones. It is not a box and not a
read-only lock. The bound that a reviewer changes no file but its review is
its prompt and the review gate, not a permission prompt, so a routine shell
read no longer stops the operator. Authors, conductors and other agents keep
the modes this ADR gave them, and an explicit ask on the reviewer keeps the
old behaviour.
