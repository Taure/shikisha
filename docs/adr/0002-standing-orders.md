# 2. A standing order may approve and merge a reviewed build

Date: 2026-12-30

## Status

Proposed

## Context

A build stops at two gates: once the reviewer accepts it, before its branch
is pushed and its pull request opened, and once the checks of that pull
request pass, before the merge. For small work in the operator's own tools
both answers are nearly always yes. The operator is asked a question whose
answer is known, and a flow waits for as long as the operator is away.

The first box (`0001-sandbox.md`) let pi's commands run unasked inside a
session. This is the same idea one level up: work the operator would wave
through goes on by itself, inside limits the operator wrote down, and the
operator can still stop it.

## Decision

1. A standing order is an entry of `orders` in the config file, read only
   from there, never from a peer, a flow or an agent
   (`shikisha_orders:decode/2`). It names the repositories it covers by the
   absolute path of their main checkout, the kinds (`build` for builds the
   operator starts, `task` for a conductor's task in those repositories,
   which then starts as a build so that it is reviewed), the sizes
   (`small` unless it says more), the last day it holds (UTC, at most 30
   days after the config was read), and paths it protects. An entry that
   is wrong in any field is left out and named in the log. A config file
   that is gone or cannot be read leaves no order in force: breaking the
   file revokes them. An order runs out by itself: nothing covers a flow
   for good.

2. Under an order, a build that comes to its gate `accepted`, with no pull
   request yet, is approved at once when:
   - the review the flow kept when it read the verdict ends with
     `HIGHEST <nonce>: <severity>` and the verdict line, the nonce being one
     only the reviewer's prompt carried, and the severity is `none`, `low`
     or `medium`, and no finding in it is tagged `[HIGH]` or `[CRITICAL]`
     (read after NFKC, so fullwidth brackets count). A review left from an
     earlier step is deleted before the reviewer starts. A review without
     that line clears nothing;
   - the commit shown at the gate changes at most 25 paths, its diff is at
     most 128 KB, it makes or touches no gitlink and no link
     (`git diff-tree`, plumbing that no setting hides a submodule from),
     and none of its paths is protected. Protected whatever the order
     says, compared without case after NFKC: any path with a part that
     starts with `.` (`.github/`, `.claude/`, `.pi/`, `.envrc`,
     `.gitmodules`, ...); a file a tool loads by itself wherever it is
     (`rebar.config`, `rebar.config.script`, `rebar.lock`, `mise*.toml`,
     `mise/`, `opencode.json`, `opencode.jsonc`, `*.app.src`, `CLAUDE.md`,
     `CLAUDE.local.md`, `AGENTS.md`, and every name of
     `shikisha_sandbox:loaded/0`, the one list the box keeps read only);
     `docs/adr/`, `_checkouts/`, `_build/` and `deps/`. `protect` adds a file or
     a directory with all under it; a rule with a glob, `.` or `..` is
     refused. Renames count as both paths.

   The approve is the operator's approve: the same push of the commit the
   gate showed, the same `gh pr create`. A build that does not clear stays
   at the gate, and the event log says why (`unordered`).

3. A pull request an order opened is merged once its checks are `green`,
   after a veto window of 15 minutes, with `--match-head-commit` of the
   commit that was shown: a branch pushed to since is not merged.
   `no_checks` is never merged by an order. The order is looked up again
   when the window ends; one that ran out or was taken out of the config by
   a reload merges nothing.

4. `shikisha flow hold ID` takes a flow out of every order, at any step,
   and calls off a timed merge. Any decision of the operator's at a gate
   does the same: a flow the operator touched is the operator's.

5. What an order did is in `events.jsonl` with the order's name: the
   `decision` events carry `order`, and the timed merge is an `ordered`
   event with its time. `shikisha flows` shows `by:NAME`, `merge:NAME@UNIX`
   or `held` in its last field.

6. The state of an order is in memory only. A flow the daemon resumes
   after a restart is held: no order acts on it again.

7. The repository an order covers is read once, when the flow starts and
   before any agent wrote in it, not from the worktree at the gate.

8. Orders come in tiers. `acts` is `["ship"]` (approve: push and open the
   pull request, the merge stays the operator's) or `["ship", "merge"]`,
   the default. `veto_minutes` sets the window before an order's merge,
   from 1 to 1440, 15 by default. `only` keeps an order to changes whose
   every path is inside its rules, a file or a directory each, as `docs/`
   for an order of documentation. Where several orders cover a flow, the
   first of the config that takes the change acts, and that order alone may
   merge what it shipped.

## Consequences

The operator reads what got done after the fact, from the pull requests and
the event log, instead of before. The review becomes load-bearing: an order
trusts the reviewer's grading. The reviewer is told to tag every finding
and write the `HIGHEST` line with its nonce; one that does not leaves the
flow at the gate. A tag anywhere in the review counts, so a review that
only mentions `[HIGH]` holds the flow too: the reading errs towards asking.

The size of a flow is the agents' own label; the caps on paths and diff
bytes are what bound what an order merges unread.

An agent in a box cannot widen an order: the config is outside the box,
and the config is refused when others may write it. An agent without a box
asks for every command, except a Vibe reviewer in smart-approve, which asks
only on the calls its classifier holds risky (amendment below). A command
the operator allows runs as the operator, who can then write the config like
any other file. Protected
paths cover the files that change what an agent may do or what runs by
itself (CI, the rules, the build, tool settings); the files of the
repository's own control plane go in the order's `protect`.

## Amendment, 2027-01-02: the reviewer's classifier does not widen an order

A Vibe reviewer in smart-approve can run a routine read without asking, so
the paragraph above no longer holds as written for that role. What an order
merges unread is still bounded by the review gate, the severity tags, the
nonce, the protected paths and the caps on paths and diff bytes, none of
which the classifier can widen. The config remains outside any box and is
still refused when others may write it.
