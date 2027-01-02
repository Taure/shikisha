# Flows: sessions that hand work to each other

Design of 2026-12-26. The question: with more than one agent, the operator
copies a plan or a diff from one session into another and pastes the answer
back. How should shikisha move work between sessions so the operator only
decides?

## What a flow is

A flow is a fixed sequence of roles that runs as one unit of work. Each role
is filled by a session of some agent. The output of a step is a file; the
next step is told which file to read. The operator is asked only at a gate.

    shikisha flow plan ~/ai/taure/kura "add batch upserts"

    author  --plan.md-->  reviewer
       ^                     |
       +-- REVISE, review ---+
                             |
               ACCEPT, or the round limit --> gate: approve, reject, send back

Three flows to start with:

| Flow | Steps | Ends with |
| --- | --- | --- |
| `plan` | author writes `plan.md`, reviewer answers with a review | an accepted plan at the gate |
| `build` | author implements a plan and runs the repo's pre-push checks; shikisha commits; reviewer reviews the diff; shikisha pushes and opens the PR | a PR at the gate |
| `task` | a build without the reviewer: the author's report and the diff go straight to the gate | a PR at the gate |
| `review` | reviewer only, on a branch or a PR | the review at the gate |

`build` can start from an accepted `plan`, so one request goes from idea to
PR with two decisions: the plan and the merge.

A `task` is for a change small and clear enough that the operator's own
read of the diff is the review. It runs the size's author in a worktree as
a build does, then goes to its gate with the reason `ready` and
`report-N.md` and `diff-N.md` among its files. Sending it back gives the
author another round, approving ships it. It saves the reviewer's session
and the rounds of review, which is most of what a build spends on a small
change. `shikisha flow task [--size SIZE] [--author ROLE] DIR TEXT` starts
one; it takes no `--reviewer` and no `--plan`.

## The conductor

A plain session does not know flows: asked to plan, it plans, then starts
writing code itself. A conductor is a flow of kind `conduct` that owns one
session, on the `conductor` role of the config, in a mode that asks before
it changes anything. The operator talks the work through with it there.
When they agree, it writes `proposal.md` in the flow's directory:

    KIND: build
    SIZE: small
    TITLE: add batch upserts
    REPO: taure/kura

    ## Goal
    ...

`KIND` is `plan` (needs a reviewed plan first), `build` or `task`, `SIZE` is
`small`, `medium` or `large` (medium where it is missing), `TITLE` is one
line of at most 200 bytes, and the spec follows the blank line. `REPO` is
the repository the flow is for, a path relative to the conductor's
directory or an absolute one: it must be that directory or under it once
`.` and `..` are read, and in a git repository
(`shikisha_flow_git:repository/2`). Without it the flow is for the
conductor's own directory, so a conductor in a directory that holds many
repositories, and is not one, must name it. A proposal is for one repository: work
that spans several is one proposal for each, and the author of a build
writes only in its own worktree, saying in its report what another
repository needs. A worktree of another repository would be outside the
one the agent works in, and its agent asks before each edit there. The flow reads the file when
the conductor's turn ends. A proposal it cannot read, or whose repository
is refused, is sent back with the reason once per text written; one it
can read puts the flow at its gate with the reason `proposed`, and the
inbox says what it would start, in which repository and on which models.

At that gate `a` starts the flow: a plan with the title and the spec as its
task, or a build or task with the spec as its plan, at the proposal's size. `1` `2`
`3` change the size, `x` drops the proposal and `s` answers it; each is told
to the conductor in a line that starts with `shikisha:`, and the conductor
goes back to talking. The flow it started is not its own: it runs and waits
at its gate as any flow does, and the conductor is told when it comes to its
gate, waits for a session, ends or fails. An approved plan is told with the
path of its plan, and the conductor proposes the builds that carry it out.
The flow names the conductor as its `parent`, and so does a build started
from such a plan; `shikisha flows` shows it last, so that what a conductor
set going can be read back as one piece of work.
A failed flow is told with the reason, and while the conductor talks its
proposal comes back to the gate after the conductor's next turn, written
again or not, so that the operator can start it again or drop it: a failed
flow is not in the inbox. The conductor's first prompt says that the
operator's approval is what starts a flow, so that it never asks the
operator to start one by hand. Only the text the operator read is
started: a proposal written again since is refused with `proposal_changed`,
and the gate shows the new one. The size only picks a pair of the config; no
model name is taken from the proposal. Closing the conductor's session ends
the conductor (`done`, `closed`).

### The conductor's tools

A conductor's session on an agent that speaks the Agent Client Protocol
(whose `shikisha_driver` module is `shikisha_acp`, today `vibe` and
`opencode`) is given the MCP servers the operator lists in the config
first, in config order, then
shikisha's own `shikisha mcp FLOW`: the daemon's own escript on its own
socket, passed in the `mcpServers` of the ACP call that opens the session,
so the agent's global config is left as it is. Configured servers are
passed only to an ACP session: a `claude` or `pi` conductor does not use
them, and helpers opened over MCP and every other session carry no
conductor mark. A daemon not started from an escript gives no shikisha
server but still passes the configured ones. The shikisha server is a
client of the socket like a script: each tool is one request from the
closed set of `shikisha_conn`.

| Tool | Does |
| --- | --- |
| `sessions` | the lines of `shikisha ls` under a header; `owner` is the flow that opened a session |
| `flows` | the lines of `shikisha flows` under a header |
| `request` | the permission request a session waits on, as `shikisha show` |
| `log` | the last lines of a session's log, tool output left out; 30 by default, at most 400 |
| `flow_file` | a file of a flow by name, as the console's flow view serves it |
| `open` | a session in a directory at or under the conductor's (read lexically), with a first prompt, an agent and a model; it is owned by the conductor's flow |
| `send`, `title`, `close` | only on a session the conductor's flow owns |
| `notes` | the notes conductors kept, numbered |
| `remember`, `forget` | keep a note of one line (at most 300 bytes, 50 notes), or drop one by number |

Configured servers come only from the `mcp` key of the operator's config
file, never from a proposal, a peer or an agent:

```json
{"mcp": [{"name": "kanpan", "command": "/home/you/.local/bin/kanpan", "args": ["mcp"]}]}
```

- An entry has exactly `name`, `command` and `args`, all required. `name` is
  1 to 64 bytes of `[a-z0-9_-]` with no leading `-`, unique across entries,
  and not `shikisha`, which is reserved for the daemon's own server. `command`
  is an absolute path of at most 4096 bytes, valid UTF-8, with no control
  bytes and no trailing `/`. `args` is at most 16 strings, each valid UTF-8
  and at most 4096 bytes without a NUL byte; an empty list is allowed. Any
  other key, `env` included, skips the entry. At most 8 entries; a bad entry
  is skipped with a warning naming it, never its command or arguments.
- The list is read when the daemon starts and again on `shikisha reload`. A
  running session keeps the list it spawned with; the next spawn, including
  an automatic restart, re-reads it. A missing, unreadable or broken config
  file, or one without `mcp`, clears the configured servers fail-closed.
- To roll out the kanpan server, add the entry above by hand, keep the real
  config file owned by the user the daemon runs as and not group or other
  writable, then run `shikisha reload` or restart the daemon. Flows and
  agents never write that file.

### The conductor's memory

Beside the config file are two files a conductor is given in its first
prompt. `conductor.md` is the operator's standing rules, at most 8 KB,
written by hand and never by shikisha. `notes.md` holds the notes
conductors kept, one line each, written only by the daemon (`remember` and
`forget`, one change at a time) and open to the operator to edit. The
prompt gives the rules first and says the notes are the conductors' own and
give way to them. A note is a request an agent makes, so `remember` and
`forget` stay among the tools an operator answers; `notes` only reads.

No tool answers a permission request, decides at a gate, renews a budget or
stops the daemon: those stay the operator's. A session the conductor opens
runs in its agent's own mode, so its requests come to the operator. The
owner and the conductor mark are saved with the session and come back with
it. Tool descriptions and output are kept short: they are part of every
turn the agent takes.

Built: `n` in the console, then `tab` past the agents to `conductor`;
`shikisha conduct DIR [TEXT]`; the `{flow, #{kind => conduct}}` request.
The conductor's session is not counted as a flow's in the inbox: its
finished turns are the operator's to answer.

## Roles, models and sizes

A flow names roles. Each role is an agent of `shikisha_driver` and a model
it may be given, written `agent:model` (`agent` alone runs the agent's own
model). The pairs come from `~/.config/shikisha/config.json`
(`$XDG_CONFIG_HOME/shikisha/config.json`, or `SHIKISHA_CONFIG`), read with
OTP `json` when the daemon starts and again on `shikisha reload`:

```json
{
  "models": {
    "opencode": ["berget/moonshotai/Kimi-K3.1-Pro"],
    "vibe": ["mistral-large-4-0"]
  },
  "flows": {
    "plan":   {"author": "vibe:mistral-medium-latest",
               "reviewer": "opencode:berget/deepseek-ai/DeepSeek-V4.1-Flash-1214"},
    "small":  {"author": "opencode:berget/deepseek-ai/DeepSeek-V4.1-Flash-1214",
               "reviewer": "vibe:mistral-medium-latest"},
    "medium": {"author": "opencode:berget/deepseek-ai/DeepSeek-V4.1-Flash-1214",
               "reviewer": "vibe:mistral-large-4-0"},
    "large":  {"author": "opencode:berget/moonshotai/Kimi-K3.1-Pro",
               "reviewer": "vibe:mistral-large-4-0"}
  },
  "families": {"mystery": "mistral"},
  "conductor": "vibe:mistral-medium-latest"
}
```

- `plan` is the pair of a plan flow; `small`, `medium` and `large` those of
  a build of that size. A build started without a size is `medium`. A pair
  the file does not set is `flow_roles` in the app env, else opencode writes
  and vibe reviews, each on its own model.
- A model a pair names may be given to its agent, as well as those listed
  under `models` and in `SHIKISHA_OPENCODE_MODELS`/`SHIKISHA_VIBE_MODELS`/
  `SHIKISHA_PI_MODELS`.
  Any other is refused with `invalid_model`.
- A model's family is read from its name (`deepseek`, `glm`, `kimi`,
  `mistral`, `devstral`, `claude`, ...), whoever serves it: GLM and DeepSeek
  are served by both providers, and Berget serves a Mistral model.
  `families` maps a part of a name to a family for a model the list does not
  know. A role on its agent's own model is of the agent's family
  (`flow_families`; opencode `kimi`, vibe `mistral`, pi `pi`, claude `claude`). A
  pair of one family is refused, in the file (the pair is left out and the
  log says so) and for a flow.
- `--author ROLE`, `--reviewer ROLE` and `--size SIZE` on the command line
  pick for one flow.
- A file that is not JSON, not a regular file or over 64 KB is left out
  whole, and the log says why. No name in it becomes an atom.

### Sizes

A plan ends with a line `SIZE: small`, `SIZE: medium` or `SIZE: large`, and
the reviewer writes its own above the verdict when it disagrees; the
reviewer's counts. Only those exact lines are read, and they pick a pair of
the file: nothing an agent writes becomes a model name. The gate says the
size and the pair its build runs, `1`, `2` and `3` change the size (`flow
size ID SIZE`), and `b` builds with it.

## Hand-offs are files

Each flow has two directories. The agents write in `.shikisha/flows/<id>/`
of the working directory:

    plan-1.md        the author's first plan
    review-1.md      the first review
    plan-2.md        the revised plan
    review-2.md

It is inside the working directory because agents ask, or refuse, when a
path is outside it. shikisha adds `.shikisha/` to `.git/info/exclude` the
first time, so nothing in it is committed by accident and no repo has to
change its `.gitignore`.

The flow's own directory, `~/.local/share/shikisha/flows/<id>/` (mode
0700), holds what the daemon writes and what it kept:

    events.jsonl     one line per event, append only
    spec.md          the spec a plan is written from
    plan-1.md        the plan as the flow read it, kept when read
    review-1.md      likewise

An agent's file is read once, trusting nothing, when its step ends, and
the copy is what the gate shows, what a pull request is made from and what
a build is given: an agent that writes its file again later changes none
of it. No agent writes the flow's own directory, and an agent in a box
reads it only: the box mounts it read only (`docs/adr/0001-sandbox.md`).

A step's prompt is short: the role's instructions, the task, and the paths
of the files to read and the file to write. Nothing is pasted from one
session into another.

## The verdict

A review ends with one line:

    VERDICT: ACCEPT

or `VERDICT: REVISE`, after findings ranked by severity, each with
`file:line`, what breaks and a fix. shikisha reads only that line for the
verdict. A build's reviewer also tags each finding `[CRITICAL]`, `[HIGH]`,
`[MEDIUM]` or `[LOW]` and writes `HIGHEST <nonce>: <severity>` (or `none`)
on the line before it, with the nonce of its prompt; a standing order reads
those (see below). `REVISE`
sends the review to the author as the next round. A review without a verdict
line is asked again once, then goes to the gate as it is.

A flow stops at the gate after `ACCEPT`, after `flow_rounds` (default 3), or
when a step fails twice to leave its file. Its sessions keep the budget every
session has; a budget of the flow as a whole is still to come.

## The state machine

`shikisha_flow` is one `gen_statem` per flow under `shikisha_flow_sup`:

    authoring -> reviewing -> authoring -> ... -> at_gate -> done
                                                         \-> failed

It opens its sessions through `shikisha_fleet` like any other session, so
admission, `max_sessions` and the free memory check apply. A session the
daemon has no room for is not a failure: the flow goes to `waiting` with
the step it could not start held, its reason `at_capacity` or `low_memory`,
rings the console's bell once, shows in the inbox, and tries again every
five seconds. Close a
session, or raise the limit, and it goes on. A waiting flow can be rejected.
Any other refusal fails the flow. A step is done
when its session goes idle after the turn and the file it was asked to write
exists. A session that waits on a permission request keeps the flow waiting;
the request is answered by the operator as it is today.

Built: flows are saved in `<socket>.flows`, beside the sessions file and
never in the repository, where an agent writes. A flow has itself saved
through `shikisha_flows` after every event that changes it, and leaves the
file when it is done, rejected or failed; a build is saved once its worktree
is made. The file holds what the flow needs to go on: its state, round,
roles, sessions, the step at work with the prompt it was given, the files it
has read, the branch, and the turns and cost of its sessions. Never a file's
text.

When the daemon starts, the sessions come back first, then `shikisha_flows`
starts each saved flow in the state it was saved in. A flow at its gate
waits there again. A step that was at work is looked at once its session is
back: if the session finished a turn after the step began, its file is read
as usual; if it is idle and did not, the step's prompt is given again; if
the session exited or is gone, the flow fails. The next flow gets an id past
every saved one.

A flow counts the turns, tokens and cost of its own sessions and the
seconds since it started, and shows them in `shikisha flows`, at its gate
in the inbox, and in a `spent` event when it ends, which also splits the
tokens by role. A turn's tokens are all it read, from a cache or not, and
all it wrote: for `claude` the four counts of its result's `usage`, for an
ACP agent the `totalTokens` of the prompt's answer (input and output where
it gives no total). Tokens are counted where the cost is not: vibe reports
none.

The prompts keep what the agents write short, since every token of a
review is read again by the author and stays in both contexts for the
rounds after: a review is findings only, at most ten; a revised plan
changes only what the findings need; a report after a fix says what changed
since the last one.

## Build

    preparing -> authoring -> reviewing -> ... -> at_gate -> pushing -> landing

Built. A build works in a git worktree of its own, beside the repository:
`<repo>-flow-<stamp>` on branch `flow/<stamp>`, where the stamp is the time
and the flow id. In `preparing` a process of the flow runs `git fetch
origin` (at most 30 seconds) and takes the remote's default branch as the
base commit: the branch `git ls-remote --symref origin HEAD` names, else
`origin/HEAD`, `origin/main` or `origin/master`. A fetch that fails stops
the flow (`fetch_failed`), so a build never starts from what an old fetch
left. Without a remote the base is `main`, else `master`. It is never the
branch the checkout is on, and the checkout is not touched: no pull. Then
it adds the worktree. Nobody waits on the flow
meanwhile. `git` is run by its full path, without a shell, its stderr read
with its output.

The author writes in `.shikisha/flows/` of the worktree, and the flow
keeps in its own directory:

    plan.md          the approved plan, copied from the plan flow
    report-1.md      what the author did and its checks, as read
    diff-1.md        `git diff <base> <head>`, written by the flow
    review-1.md
    pr.md            the pull request's body, written by the flow
    push-1.md        what a failed push or `gh pr create` said
    commit-1.md      what a failed commit said

The author runs the repository's checks and neither commits nor pushes:
its commands may run in a box that cannot write the repository
(`docs/adr/0001-sandbox.md`). Its report starts with a line `PR: <title>`,
a conventional commit. When its step ends the flow commits everything git
does not ignore in the worktree with that title, hooks off; a commit that
fails writes `commit-N.md` and goes to the gate as `commit_failed`. An
author that changed nothing goes to the gate as `no_changes`, without a
review: approving ends the flow `done` with no pull request, as a question
that reading answered should. The reviewer reads the report and the diff
and changes no file but its review. A Vibe reviewer starts in
`smart-approve`, so its routine reads run without a card and a risky call
still asks; an explicit `ask` keeps the old behaviour. `REVISE` asks the
author to fix and report again. Sent back after
its pull request is open, the author fixes the worktree, the flow commits
it and comes to the gate as `ready` with the new diff, and approving pushes
the branch again. A worktree that holds another git repository is not
committed. A failed commit cannot be approved, and neither can a gate whose
diff could not be made: send it back or reject it.

Approving at the gate moves the flow to `pushing`, where the daemon itself,
not an agent, runs `git push --set-upstream origin flow/<stamp>` from the
worktree and then `gh pr create --repo=<owner>/<name> --head=flow/<stamp>
--title=... --body-file=pr.md` from `/`, the repository read from origin's
URL, which has to be one of github.com. Only a branch named `flow/` is
pushed, never with force, and only at the commit whose diff the gate
showed. The
title is the last `PR:` line of the reports (one that starts with `-` is
not taken), else the last commit's subject, else the first line of the
task; the body is the reports. The URL `gh` prints is taken only through
`shikisha_flow_gh:pr/1`, and the flow goes to landing. A push or `gh` that
fails writes `push-N.md` and goes to the gate as `push_failed`, where
approving tries again. A failed or rejected build leaves its worktree.

A build of a plan flow needs that flow approved (`done`), and is given its
last plan. The plan is read before the flow starts, so that the flow never
calls the registry that is starting it. Where the default branch has moved
since the plan read it, the author is told by how many commits, and to
check that the plan still fits.

## Landing

A pull request of github.com (`https://github.com/OWNER/REPO/pull/N` and
nothing else, `shikisha_flow_gh:pr/1`) is not the end of a build or a
task. The flow closes its sessions and goes to `landing`, where the daemon
runs `gh` itself, by its full path, from `/`, so that no checkout is taken
for the repository: every minute `gh pr checks URL --json name,bucket,link`,
and once the checks end, `gh pr view URL --json state,mergeable`. Watching
spends no tokens. Then it goes to its gate:

| Reason | When |
| --- | --- |
| `green` | every check passed or was skipped, and GitHub would merge it |
| `no_checks` | no check reported after five looks, and GitHub would merge it |
| `red` | a check failed or was cancelled; `checks-N.md` lists them |
| `conflict` | GitHub would not merge it as it stands |
| `merge_failed` | `gh pr merge` refused; `merge-N.md` holds what it said |
| `unwatched` | `gh` gave no answer five looks in a row (not found, not logged in, offline) |

A pull request merged or closed on GitHub meanwhile ends the flow
(`merged`, `pr_closed`). At the gate `M` merges (`shikisha flow merge ID`,
the `merge` decision): `gh pr merge URL --squash --delete-branch`, only
from `green`, `no_checks` or `merge_failed`. `a` does not merge. `s` sends
it back: a new author session is told the pull request, the branch, the
note and the checks file, fixes, pushes the same branch, reports, and the
flow watches again. `x` ends the flow and leaves the pull request open.
Nothing merges without `M`, a shifted key so that `m`, which switches a
session's mode in the list, is never a merge. `gh pr create` that prints
no pull request of github.com is a `push_failed` gate with what it printed.

## Standing orders

An order in the config's `orders` (`docs/adr/0002-standing-orders.md`,
`shikisha_orders`) lets a small build of a repository it names go on
without the operator:

    "orders": [
      {"name": "docs", "repos": ["/home/me/src/shikisha"],
       "kinds": ["build", "task"], "sizes": ["small", "medium"],
       "until": "2027-01-06", "only": ["docs/", "README.md"],
       "veto_minutes": 5},
      {"name": "own-tools", "repos": ["/home/me/src/shikisha"],
       "kinds": ["build", "task"], "sizes": ["small"], "until": "2027-01-06",
       "protect": ["src/shikisha_conn.erl", "src/shikisha_sandbox.erl",
                   "src/shikisha_orders.erl", "src/shikisha_flow.erl",
                   "src/shikisha_flow_git.erl", "src/shikisha_flow_gh.erl",
                   "src/shikisha_config.erl", "src/shikisha_pi.erl"]},
      {"name": "libs", "repos": ["/home/me/src/kura"],
       "kinds": ["build", "task"], "sizes": ["small", "medium"],
       "until": "2027-01-06", "acts": ["ship"]}
    ]

An `accepted` build whose review ends with `HIGHEST <nonce>: none`, `low`
or `medium` (the nonce is the one in the reviewer's prompt) and tags no
finding `[HIGH]` or `[CRITICAL]`, and whose commit changes at most 25
paths, none protected, in a diff of at most 128 KB, is approved at once.
Once its pull request is `green`, it is merged after the order's
`veto_minutes` (15 by default), only at the commit that was shown. An order
with `"acts": ["ship"]` stops at the pull request: the merge is the
operator's. One with `only` takes a change only when every path is inside
its rules. The first order of the config that takes a change acts. `shikisha flow hold ID` holds a flow: no order
acts on it again. Any other decision at a gate does the same, and so does
a daemon restart. An order ends with its `until` day, at most 30 days out;
a config file that is gone or broken revokes every order.

## Plans read the default branch

A plan is written against the code its build will start from. In
`preparing` a plan flow makes a worktree beside the repository,
`<repo>-plan-<stamp>`, on no branch, at the latest default branch, found
as a build finds it, and its author and reviewer work there and write in
its `.shikisha/flows/`. The base commit is in the `started` event and in
the flow's info. A plan from a session (`h`, `--from`) has that session
write `spec.md` in its own checkout first; the spec is kept in the flow's
own directory, which stays the same, with a `snapshot` event. A
directory in no repository is read as it is. The worktree stays when the
flow ends, as a build's does.

The conductor stays in the operator's checkout, since it talks about what
the operator is working on, and its first prompt says where that checkout
stands: its branch, how far behind and ahead of the default branch as last
fetched, and changes not committed (`shikisha_flow_git:standing/1`, no
fetch). What it proposes reads the latest default branch. A conductor in a
directory that is in no repository is told that each proposal names its
repository.

## The operator's inbox

One view lists what waits on the operator, oldest first:

- permission requests of any session, flow or not; a flow's says which
  flow and role it is for;
- turns that ended and were not read, except a flow's session's: the flow
  reads those;
- flows at the gate, with the reason and the round. A flow out of rounds
  is one of them;
- flows waiting for a session, which can be read and rejected.

Built: `w` in the console. `enter` goes to a session, where its request is
answered as always. On a flow at the gate: `a` approves, `x` rejects, `s`
sends it back with a note, which becomes the next round's input. On a plan
at the gate `b` approves it and starts the build of it (`shikisha flow
approve ID --build`, the `build` request); a build at its gate has no such
key, since approving a build ships it. An entry
is picked by what it is, a request of a session or a flow, never by its
place in the list, so a key acts on the entry the operator saw. The header
counts the inbox, the window title says how many wait, and the bell rings
when a flow comes to its gate, fails or starts waiting, as it does for a
session. A session a flow opened rings even when it already asks in the
first view that shows it: its agent can ask before the next one. `status`
carries the flows, each asked for its state with a limit of half a second:
one busy longer is left out of that frame.

`enter` on a flow reads its files in the console, the newest first: the
review, then with `tab` or `]` and `[` the plan, the report, the diff, the
spec. A diff is shown by its lines, anything else as markdown, and `a`, `x`
and `s` decide the flow from there. The console asks for a file with
`{flow_file, Id, Name}` once per name: the daemon answers only a name the
flow has read itself (`files` of its info), read again trusting nothing,
so no path from a console reaches the disk.

## Commands

| Command | Action |
| --- | --- |
| `shikisha new --agent AGENT [--mode MODE] DIR [TEXT]` | as today, with the agent picked |
| `shikisha conduct DIR [TEXT]` | open a conductor; prints its flow's id |
| `shikisha flow plan DIR TEXT` | start a plan flow; prints its id |
| `shikisha flow build DIR TEXT`, `shikisha flow build --plan ID` | start a build flow, from a text or an approved plan |
| `shikisha flow task DIR TEXT` | start a task flow: a build without a reviewer |
| `shikisha flow merge ID` | squash-merge the pull request of a flow whose checks passed |
| `shikisha flow hold ID` | no standing order acts on the flow again |
| `shikisha flow review DIR [PR]` | start a review flow |
| `shikisha flows` | list the flows, one per line |
| `shikisha flow approve ID` | approve at the gate |
| `shikisha flow reject ID [REASON]` | end the flow |
| `shikisha flow back ID TEXT` | send it back for another round |
| `shikisha flow wait ID [SECONDS]` | wait until the flow is at the gate or ended |

## Evidence

`events.jsonl` records who did what: a step started (role, agent, model), a
file written (path and sha256, not the content), a verdict, the operator's
decision and its note, tokens per step. It is enough to answer later which
model proposed a change, which model objected, what changed, and who
approved it.

An optional exporter sends the same events as OpenTelemetry spans over
OTLP/HTTP JSON with `httpc`, so no runtime dependency is added. A step is a
`gen_ai.invoke_agent` span; the operator's decision is an internal span. The
endpoint comes from `SHIKISHA_OTLP_ENDPOINT` and resource attributes from
`OTEL_RESOURCE_ATTRIBUTES`. Content is never sent; only hashes.

## Rules this keeps

The rules in `CLAUDE.md` hold for flows as for sessions. The ones a flow
touches:

- A flow never answers a permission request. Its sessions ask the operator
  like any other session, one named request at a time.
- Everything a flow reads was written by an agent or is on disk, so it is
  read trusting nothing: a regular file, not a link, inside the flow
  directory, of at most 1 MB of UTF-8, and the verdict matched as one exact
  line. A file that fails is a step asked again, then the gate, never a
  crash.
- The flows file is read trusting nothing, by `shikisha_flow_store`: a
  regular file of at most 1 MB, at most 64 flows, every field checked. A
  state, reason, role or kind is matched from a closed set, an agent by
  `shikisha_driver:agent/1`, a path must be absolute, the file of a step
  must be in the flow's directory and named as a flow names its files, the
  branch and base must look like what a build makes, and numbers are in a
  real range. An entry that fails is no flow; a file that cannot be read is
  moved to `.bad`. Only the process of a flow can change its entry, and a
  peer cannot start a flow with `resume`.
- A file's text reaches the terminal only through `shikisha_screen`, like a
  session's log. Session and file text never reach the daemon's log.
- The flow commands are new requests in the closed set of
  `shikisha_conn:handle/1`, and the protocol version is bumped. A role's
  agent from a command or `.shikisha/flows.config` is matched by
  `shikisha_driver:agent/1`, never made into an atom.
- `.shikisha/` goes into the exclude file of the repository's common git
  directory, which in a worktree is not the `.git` in the working directory.
  shikisha writes that file itself. The only `git` it runs is a build's:
  remote, fetch, ls-remote, rev-parse, worktree add, diff, log, and on
  approve a push of the flow's own `flow/` branch, never with force.
- The OTLP exporter is off unless its endpoint is set. It is the daemon's
  only outbound connection, and it sends hashes, never content.
- Tests run flows against `fake_acp`. The live suite is not needed for a
  flow change.

## Order of work

1. `shikisha new --agent`. Done.
2. `shikisha_flow` with the `plan` flow, files, verdict, gate, and the
   commands for it. Done: `shikisha flows` and `flow wait` run it without an
   inbox view.
2a. The front door. Done: `f` in the console starts a flow; `h`, or
   `flow plan --from ID`, has a session the operator talked the work through
   with write `spec.md` (Goal, Decisions, Constraints, Out of scope, Done
   when, Open questions; the layout of GitHub Spec Kit's spec), and the flow
   plans from it. A plan ends with a Tasks section.
3. Saved flows that resume after a daemon restart, with the turns, cost and
   time of each flow. Done.
4. `build` flows. Done: a worktree beside the repository, a report and a
   diff for the reviewer, and a ship step after approve. `review` flows are
   still to come.
5. The inbox view in the console. Done, with a view of a flow's files.
6. The OTLP exporter.

From item 3 on, the work is planned with `shikisha flow plan` itself.

## Not in scope

- Agents that talk to each other freely. A flow is a fixed sequence the
  operator can read in one line.
- Flows over API keys without a CLI agent. That is gakudan's job, through
  sekisho.
- Running flows in parallel on one working directory. One flow per
  directory; use a worktree beside the repo for a second.
