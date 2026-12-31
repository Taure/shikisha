# shikisha

[![CI](https://github.com/Taure/shikisha/actions/workflows/ci.yml/badge.svg)](https://github.com/Taure/shikisha/actions/workflows/ci.yml)

指揮者, conductor. Supervised Claude Code sessions with a terminal console.

Each session is one OTP process that owns one `claude` CLI process over a
port. The sessions live in a background daemon. The console attaches to it,
lists every session, shows which ones wait on you, and lets you answer
permission prompts, send messages, interrupt and close them. Detaching leaves
the sessions running.

Status: spike. It works against Claude Code 2.1; the stream format it reads is
the CLI's `stream-json`, which can change between CLI versions.

## Install

shikisha is one file. It needs Erlang/OTP 29 or later and the `claude` CLI on
the PATH. It runs on Linux and macOS: the test suites and a run of the console
in a terminal pass on both for every change. On macOS that is all the use it
has had so far.

Download `shikisha` from the
[latest release](https://github.com/Taure/shikisha/releases/latest), make it
executable and put it on your PATH:

```sh
curl -fLO https://github.com/Taure/shikisha/releases/latest/download/shikisha
chmod +x shikisha
./shikisha
```

`shikisha.sha256` beside it holds the checksum. Or build it from source, which
also needs rebar3:

```sh
rebar3 escriptize
_build/default/bin/shikisha
```

## Use

| Command | Action |
| --- | --- |
| `shikisha` | attach the console, starting the daemon if none is running |
| `shikisha stop` | stop the daemon; its sessions resume at the next start |
| `shikisha stop --forget` | close every session for good and stop the daemon |
| `shikisha daemon` | run the daemon in the foreground |
| `shikisha reload` | load a new build into the running daemon |
| `shikisha new [--agent AGENT] [--mode MODE] [--model MODEL] DIR [TEXT]` | open a session in `DIR`, `TEXT` its first prompt; prints its id. For opencode, vibe and pi `MODEL` must be listed (see Models) |
| `shikisha ls` | list the sessions, one per line |
| `shikisha show ID` | print the permission request a session waits on, all of it |
| `shikisha send ID TEXT` | send a message to a session |
| `shikisha title ID TEXT` | rename a session |
| `shikisha wait ID [SECONDS]` | wait until a session waits on you, and print its state: `idle`, `awaiting_permission` or `exited`; status 1 when the time runs out |
| `shikisha renew ID` | let a session that spent its budget go on |
| `shikisha fresh ID` | start a session over from a handoff it writes |
| `shikisha close ID` | close a session for good, as `x` does in the console; a flow it belongs to fails |
| `shikisha allow ID REQUEST` | allow that permission request |
| `shikisha deny ID REQUEST [REASON]` | deny it, and tell the session why |
| `shikisha conduct DIR [TEXT]` | open a conductor in `DIR`, `TEXT` its first words: it talks the work through and proposes flows; prints its flow's id |
| `shikisha mcp FLOW` | the MCP server a conductor's agent starts for its tools, after the servers the config lists (see `docs/flows.md`); not for use by hand |
| `shikisha flow plan [--author AGENT] [--reviewer AGENT] DIR TEXT` | start a plan flow in `DIR`; prints its id |
| `shikisha flow plan [--author AGENT] [--reviewer AGENT] --from ID` | have session `ID` write a spec of what you talked about, then plan from it |
| `shikisha flow build [--author AGENT] [--reviewer AGENT] DIR TEXT` | start a build flow in a worktree beside `DIR`'s repository |
| `shikisha flow build [--author AGENT] [--reviewer AGENT] --plan ID` | build the plan of approved plan flow `ID` |
| `shikisha flow task [--author AGENT] DIR TEXT` | a build without a reviewer: the gate shows the author's report and diff |
| `shikisha flow merge ID` | squash-merge the pull request of a flow whose checks passed |
| `shikisha flows` | list the flows, one per line |
| `shikisha flow wait ID [SECONDS]` | wait until a flow is at its gate or ended, and print its state |
| `shikisha flow approve ID` | approve a flow at its gate |
| `shikisha flow approve ID --build` | approve a plan flow at its gate and start its build; prints the build's id |
| `shikisha flow reject ID [REASON]` | end a flow at its gate |
| `shikisha flow back ID TEXT` | send a flow at its gate back for another round |

| Key | Action |
| --- | --- |
| `n` | new session: directory, then an optional first prompt; `tab` at the directory picks the agent, or a conductor that proposes flows |
| `f` | new flow: directory, then the task |
| `h` | hand the selected session's talk to a flow: it writes `spec.md`, the flow plans from it |
| `w` | what waits on you: permission requests (a flow's say which flow and role), finished turns, flows at their gate or waiting for a session; on a flow `enter` reads its files (`tab` the next one), `a` approves it, `b` approves a plan and starts its build, `x` rejects it, `s` sends it back with a note |
| `i` or `enter` | send a message to the selected session |
| `a` / `d` | allow or deny the oldest permission request |
| `D` | deny and tell the session why |
| `v` | read the whole permission request before you answer |
| `m` | switch the permission mode: ask, edits, auto, plan |
| `c` | interrupt the running turn |
| `C` | renew the budget of a session that spent it |
| `F` | start the session over from a handoff it writes |
| `x` | close the session and kill its `claude` process and what it started |
| `r` | rename the session |
| `o` | write the whole log into the terminal's own scrollback |
| `tab` | jump to the next session that waits on you: a permission request, or a turn you have not read |
| `up` `down` `j` `k` | select; while zoomed, `up` `down` scroll the log a row |
| `pgup` `pgdn` | scroll the log a page |
| `ctrl+u` `ctrl+d` | scroll the log half a page |
| `shift+up` `shift+down` | scroll the log a row |
| `g` `home` | the oldest line of the log |
| `G` `end` | the newest line, and follow what arrives |
| `{` `}` | the prompt before, the prompt after |
| `t` | show or hide what the tools gave back |
| `z` | zoom: the log takes the whole screen, the session list is hidden |
| `/` | search the log; `[` older match, `]` newer, `esc` clears |
| `b` | bell on or off |
| `?` | list the keys |
| `q` | detach, the sessions keep running |

The log stays where you scrolled it. New lines arrive below without moving
what you read, the rule above the log says how many newer lines there are,
and `G` or `end` goes back to the newest and follows it. Each session is read
where you left it, and writing a message follows its answer. A session keeps
its last 10,000 to 20,000 lines as they show with the details hidden, at
most 30,000 to 60,000 lines with them, and at most 4 to 8 MB of text; the
console fetches only the lines it does not have yet.

What a tool call gave back is one line under the call. The rest of it, up to
200 lines, is kept and shown under that line when you press `t`; `t` again
hides it. Showing or hiding it does not move the line you read. A search
looks in it too, and shows it to go to a match there. `{` and `}`
put the prompt before or after the one at the top of the screen at the top,
so a long session is read turn by turn. This works the same for every agent.

`o` leaves the console's screen and writes the whole log of the session
into the terminal's own scrollback, so the terminal's scrolling, search and
copy work on it, as does tmux copy mode. A line is written whole and wrapped by
the terminal, so a copied line is one line. Any key goes back to the console;
the log stays in the scrollback after you detach.

While you type, `alt+enter` adds a line and a paste keeps its line breaks. A
paste is only ever text: outside an input line it is ignored, so pasted
characters cannot allow a request or close a session.

The terminal bell rings when a session stops working or asks about a tool
call. `b` turns it off for this console, and `SHIKISHA_BELL=off` starts the
console with it off.

The log shows the first 200 lines of a long permission request. `v` shows all
of it, every field whole, and `a`, `d` and `D` answer from there. The rule
above it says which rows of how many you are looking at, the last row says
that the request ends there, and a run of 32 or more blanks is written out as
`[5000 blanks]`, so nothing can sit out of sight below what looks like the
end. The view is of one request: when that one is answered elsewhere or
withdrawn, the view closes, and no key answers the request behind it.

An answer is always for one request. `a`, `d` and `D` send the id of the
request the footer or the view shows, and the daemon refuses an answer for
any other: if the session has moved on to another request while you typed a
reason, nothing is denied or allowed and the console says so.

A search matches the text as typed, without regard to case, and marks every
match; the rule above the log says which one you are at. It stays on that
match while new lines arrive. A search is at most 512 bytes long.

Lines are measured in terminal columns: CJK, Hangul, fullwidth forms and
emoji count as two, and a character built from several counts each of them.
Where terminals differ the table takes the larger number, so a line may end a
few columns early, and is never cut off by the terminal with text still on
it. A single character wider than the whole row is the one exception: it gets
a row to itself.

The log is coloured by what a line is: your prompts, tool calls, results,
errors, permission requests and the end of a turn. It renders the markdown in
assistant messages: headings, bold, italic, strikethrough, inline code, links,
lists, quotes, rules and fenced code blocks. A code block with a language is
syntax highlighted (Erlang, Elixir, shell, Python, Ruby, JavaScript and
TypeScript, Go, Rust, the C family, Lua, SQL, JSON, YAML, TOML, HCL,
Dockerfile and diffs); the highlighter knows comments, strings, numbers and
keywords, not grammar. A table is drawn in aligned columns, with the
alignment its delimiter row asks for.

## Permission modes

Every session has a permission mode, shown in the list. It is the CLI's own
`--permission-mode`:

| Shown | Mode | The CLI then |
| --- | --- | --- |
| `ask` | `default` | asks you about every tool call your settings do not allow |
| `edits` | `acceptEdits` | accepts file edits, asks about the rest |
| `auto` | `auto` | decides by itself what is safe and asks about what is not |
| `plan` | `plan` | plans without changing anything |

A session starts in the mode your Claude Code settings give it. Press `tab` at
the prompt of a new session to pick another one, or `m` on a running session
to switch. The list shows what the CLI reports, so it also follows a change
the session makes itself, such as leaving plan mode. shikisha never sets
`bypassPermissions` or `dontAsk`, from the console or over the socket.

## Flows

A flow hands work between two sessions of different agents, so you do not
copy a plan or a review from one session into the other. `shikisha flow plan
DIR TEXT` has an author write a plan for `TEXT` and a reviewer of another
model family challenge it, round after round, until the reviewer accepts or
three rounds have passed. Then the flow waits at its gate for you to approve,
reject or send it back. By default opencode writes and vibe reviews, each on
its own model; the config file (see Models) sets the agent and model of
each role for a plan and for a build of each size, and `--author`,
`--reviewer` (`agent` or `agent:model`) and `--size` pick for one flow. A
plan ends with its size; the gate says the size and the models the build
will run, `1` `2` `3` change it and `b` builds with it. The agents write
in `.shikisha/flows/` of `DIR`; what the gate shows, and the event log, are
in the flow's own directory under `~/.local/share/shikisha/flows/`.

To decide what to do before anything runs, open a conductor: `n`, then
`tab` to `conductor` in the console, or `shikisha conduct DIR [TEXT]`. It is
a session that talks the work through with you and changes nothing; when you
agree it writes a proposal (kind, size, title, repository, spec) and waits
in the inbox. `a` starts the plan or build flow it proposes, on the models
of its size, `1` `2` `3` change the size, `x` drops it and `s` answers it.
The conductor is told how the flows it started go; a flow that fails puts
its proposal back in the inbox after the conductor's next turn. A conductor
can run in a directory that holds many repositories, such as `~/src`: each
proposal then names its repository under it. See `docs/flows.md`.

To think something through first, talk it over in an ordinary session, then
press `h` on it (or `shikisha flow plan --from ID`). That session writes a
short `spec.md` (goal, decisions, constraints, out of scope, done when, open
questions) and the flow plans from it. The session stays yours: the flow
does not close it.

A plan is read in a worktree of the latest default branch beside the
repository (`<repo>-plan-<stamp>`), not in your checkout, so it describes
the code its build will start from; a build of a plan on a default branch
that has moved since is told so. A conductor stays in your checkout and is
told its branch and how far it is from the default branch.

`shikisha flow build --plan ID` takes an approved plan to a pull request;
`b` at a plan's gate in the console, or `shikisha flow approve ID --build`,
approves the plan and starts its build in one step.
shikisha fetches, makes a git worktree beside the repository on a branch
`flow/<stamp>` from the remote's default branch as the fetch found it (from
`main` without a remote, never from the branch you have checked out; a
failed fetch stops the flow), and the author implements
the plan there and runs the checks, and shikisha commits what it leaves.
The reviewer reads the report
and the diff, which shikisha writes for it, so it runs nothing. Approve at
the gate and shikisha itself pushes the branch and opens the pull request
with `gh`, titled from the author's `PR:` line; its URL is the eleventh
field of `shikisha flows`. An author that changed nothing stops at the
gate as `no_changes`, and approving that ends the flow without a pull
request. The worktree stays for you
to remove. `flow build DIR TEXT` builds from a text instead of a plan.

A flow that needs a session when `max_sessions` are live, or memory is
short, waits for one in state `waiting` and goes on by itself once you
close a session.

Flows are saved beside the socket and go on after a daemon restart: one at
its gate waits there again, and a step at work is asked again once its
session is back. `shikisha flows` ends with the turns, cost and seconds
each flow has taken, then its size, the models and the tokens it took,
what a standing order does with it, and the conductor that started it. The design, and what is still to come, is in
[docs/flows.md](docs/flows.md).

## Other agents

A session runs `claude` unless you pick another agent. Press `tab` where a
new session asks for its directory, or give `--agent` to `shikisha new`:

| Agent | Starts | For |
| --- | --- | --- |
| `claude` | `claude -p` | Claude Code |
| `opencode` | `opencode acp` | [OpenCode](https://opencode.ai/docs/acp/), which is what Berget Code runs on |
| `vibe` | `vibe-acp` | [Mistral Vibe](https://github.com/mistralai/mistral-vibe) |
| `pi` | `pi --mode rpc` | [pi](https://pi.dev), which Berget Code also supports |

`opencode` and `vibe` speak the [Agent Client Protocol](https://agentclientprotocol.com).
Mistral Vibe has been run for real: turns, permission requests, an interrupt,
a resume and a daemon restart. OpenCode 1.19 has been run for real: turns,
tool calls, a resume and a daemon restart. It asks for no permission by
default; set `permission` in its own config to have it ask. Install the agent and
sign in to it yourself; shikisha starts what is on the PATH and tells you
what the agent answers when it opens no session.

What is different for such an agent:

- Its modes are its own, and some of them approve things by themselves. The
  list shows the mode the agent reports. For Vibe you can pick between
  `accept-edits`, which it starts in and which approves edits of files
  without asking, `ask`, and `smart-approve`, Vibe's counterpart of claude's
  `auto`: a Mistral model runs the calls it holds safe, refuses the risky
  ones it was not asked for, and asks you for writes that decide what runs
  later, writes outside the project, a call it refused before and after
  three refusals in a row. A question left unanswered for five minutes is a
  refusal. Pick a mode with `tab` at the prompt of a new session, `m` on a
  running one or `--mode`. Vibe's `auto-approve` is never set from
  shikisha. The mode you picked is asked for again each time the agent
  is started anew, also when it had moved itself to another. Even in `ask`, Vibe runs commands it holds to be harmless,
  such as `ls`, without asking. For OpenCode no mode is set yet.
- A permission request is allowed for the one call it names. The agent's own
  "always allow" is never picked, and a request that offers nothing else is
  refused for you, with a line in the log.
- A request is named by shikisha, not by the id the agent gave it. The agent
  may use its id again for another call, and an answer must reach the request
  you read and no other.
- A denial carries no reason: the protocol has no place for one.
- The agent may ask to read your files or run a terminal through shikisha.
  It is told no; it has its own tools for that.
- What the agent writes to stderr is dropped. Start the agent by hand to
  read it.
- When a tool call ends, the first line of what it gave back is logged.
  Where another call or text came between, that line starts with the call
  it belongs to, such as `⎿ bash ls: …`.
- The cost is what the agent reports, when it reports one in dollars. Vibe
  reports tokens and no cost, so its sessions show `$0.00`; the tokens of
  every agent are counted (`tokens` of a session, the last field of
  `shikisha flows`). An
  agent that keeps the total of a conversation it took up again may have what
  that cost before counted a second time, unless it says the total before
  your first prompt.
- When the agent no longer has a conversation it is asked to take up again, a
  new one starts and the log says so. When it fails for another reason, such
  as a sign-in that ran out, the session keeps the conversation and asks for
  it again at your next prompt.

## From the shell

`ls`, `show`, `send`, `allow` and `deny` talk to a daemon that is already
running and never start one.

```sh
$ shikisha ls
1	awaiting_permission	default	3	0.12	/home/me/app	toolu_01ab	Bash rebar3 ct	fix the flaky test	claude
2	idle	plan	1	0.02	/home/me/lib	-	-	plan the release	claude
$ shikisha show 1
toolu_01ab	Bash
command: rebar3 ct
description: Run the suites
$ shikisha allow 1 toolu_01ab
$ shikisha send 2 go ahead with the plan
```

A line of `ls` is the id, the state, the permission mode, the turns, the cost
in dollars, the directory, the id of the request the session waits on, what
that request asks, the title, the agent and the model the agent reports,
with a tab between them and `-` for a field that is empty. The console shows
the agent and model in the session list (`opencode:DeepSeek-V4.1-Flash-1214`)
and all of the model in the rule over a session's log.

- What `ls` prints of a request is a summary for a person: the tool and the
  first line of its command or path, cut at 200 characters. It is not the
  request.
  `show` prints the request: its id and the tool on the first line, then
  every field of the input, whole.
- `allow` and `deny` name the request they answer, with the id that `ls` and
  `show` print. Only the oldest request of a session can be answered, and an
  answer for any other is refused with exit status 1. So what a script allows
  is what it read, never a request that arrived in between.
- A command prints nothing on stderr and exits with 0 when it worked. It
  exits with 1 and one line on stderr when it did not: no daemon, a session
  or request that is gone, a daemon from another build, or no answer within
  ten seconds. It exits with 64 and the usage on stderr when the arguments
  are not a command.
- Text from a session never holds a tab, a line break or another control or
  format character here: each is printed as a space, so a field is always one
  field and a line one line. A field that is not UTF-8 is printed as `?`.
- Arguments are read as UTF-8 and output is written as UTF-8, whatever the
  locale says.

From `rebar3 shell` the same operations are functions in `shikisha`:
`start_session/1`, `sessions/0`, `send/2`, `allow/2`, `deny/2`, `deny/3`,
`mode/2`, `interrupt/1`, `log/1`, `styled/1`, `stop_session/1`, `watch/0`.
`allow` and `deny` take the session and the id of the request, as `info/1`
lists it under `pending`. `log/1` returns plain text
lines, `styled/1` the same lines as `{Styles, Text}` spans. A session
started with `args` is not saved for the next daemon: the arguments are not
in the sessions file, and without them it would come back as another session.

## Notifications

The console shows what waits on you only while it is open. With `notify`
in `~/.config/shikisha/config.json`, the daemon also runs a command each
time a permission request or a flow's gate comes to wait, with a title and
a body as its last two arguments: a program by its full path, without a
shell, at most once a second. They say what waits and in which directory,
never what an agent wrote, since a notification can show on a locked
screen. The daemon reads the file only when no one else may write it.

```json
{"notify": ["/usr/bin/notify-send", "-a", "shikisha"]}
```

On WSL, [scripts/notify-wsl](scripts/notify-wsl) shows a Windows toast:

```json
{"notify": ["/home/you/.local/bin/notify-wsl"]}
```

`shikisha waiting` prints what waits, one entry a line, as the console's
inbox (`w`) holds it, and `shikisha waiting --count` how many, for a status
line.

## Daemon

The first `shikisha` starts the daemon detached from the terminal. Sessions
keep running after `q` and after the terminal closes. Any number of consoles
can attach at the same time and see the same sessions.

- The daemon exits by itself when the last console detaches and no session is
  left. `shikisha stop` stops it at once.
- Sessions survive the daemon. It saves which sessions are open, and the next
  daemon starts `claude --resume` for each of them: after `shikisha stop`, a
  reboot or a crash they are back in the list with their id, directory, mode,
  turns and cost, waiting for you. Their logs come back as well, with the
  same line numbers, and a turn that was running when the daemon stopped is
  cut off. Closing a session
  with `x`, or all of them with `shikisha stop --forget`, is what ends one for
  good.
- A saved session that cannot start, because `max_sessions` are live or
  memory is short, stays saved and is tried again at the next start. Until
  then it is not in the list; `shikisha stop` counts it among the saved ones
  and `shikisha stop --forget` drops it. One whose directory no longer exists
  is dropped.
- A sessions file the daemon cannot read, such as one a newer build wrote, is
  not overwritten. It is moved to `sock.sessions.bad` and the daemon starts
  without sessions.
- Console and daemon talk over a unix socket at
  `~/.cache/shikisha/run/sock`, in a directory only you can enter.
  `SHIKISHA_SOCKET` picks another path, at most 100 bytes long. Whoever can
  open the socket can drive your sessions, so its directory has to be mode
  700; console and daemon refuse anything more open.
- The daemon keeps the environment and the `SHIKISHA_CLAUDE` setting of the
  console that started it. Run `shikisha stop` to pick up a change.
- A console and a daemon from different builds refuse to talk. Run
  `shikisha stop` and start again; the sessions come back. A v0.1 daemon does not
  save them, so the upgrade from v0.1 still closes them. `shikisha stop` from
  a build other than the daemon's also closes them, and says so.
- The daemon logs to `~/.cache/shikisha/log/shikisha.log`.
- On macOS the socket is `~/Library/Caches/shikisha/run/sock` and the log
  `~/Library/Logs/shikisha/shikisha.log`.

### A new build without stopping

`shikisha reload` makes the running daemon load the modules that differ in
the escript it was started from, so build to the same path first. The sessions
keep running and keep their `claude` processes; a turn in progress is not
interrupted.

```sh
$ rebar3 escriptize
$ shikisha reload
shikisha: loaded shikisha_fleet shikisha_session from /home/me/shikisha/_build/default/bin/shikisha, the sessions kept running
```

- The daemon reads its own escript. `reload` carries no path and no code, so
  whoever can reach the socket can only make the daemon load what is already
  in that file.
- Only modules of shikisha are loaded, and only the ones that changed. The
  answer and the daemon's log name the file they came from, and the log the
  checksum of each. A file that any user may write to is not loaded.
- All or nothing: the fleet and every session are paused while the code
  changes. If one of them does not pause within two seconds, nothing is
  loaded and `reload` says so; try again when that session is less busy.
- If the new build speaks another protocol version, the attached consoles are
  disconnected. Start them again from the new build. With no session open
  the daemon then has nothing left to do and exits, as it does when the last
  console detaches; the next `shikisha` starts the new build.
- Erlang keeps two versions of a module. A process that still runs the
  version from before the previous reload blocks the next one; `reload` then
  says which module, and works a few seconds later.
- A reload changes code, not the running system: a change to the supervision
  tree or to the daemon's environment takes effect only after
  `shikisha stop`, and a session keeps the `claude` process it has. When in
  doubt, stop and start.

## What a session does

- States: `working`, `awaiting_permission`, `idle`, `exited`.
- In the console, a session whose turn ended says `your turn` in bold green
  until a console has shown its log; then it says `idle`, dimmed. Only
  `your turn` and `permission` count as waiting on you, in the header and
  for `tab`. Whether a turn was read is kept by the daemon, so it holds
  across consoles and after you detach, but not across a daemon restart.
- In the log, what the agent says starts with a vermilion `✦`; a tool it
  runs starts with `▸` and its name in tan, and what it gives back is
  dimmed. What a tool with a short name was called with starts in one
  column, so a run of calls reads down.
- A long line wraps where a word ends, and its later rows are set in under
  the text past its mark. A word wider than the row is cut at its edge.
- While the selected session works, the rule under its log spins, a light
  passes over `Working` and it says how long the turn has run. Every session
  that works has a spinner before its state in the list. The console draws
  ten frames a second only while one works. The accents are asobi.dev's, as
  24-bit text colours; the console never paints a background.
- A permission prompt from the CLI parks the session until you answer it.
  The prompt shows the first line of the command, at most 200 characters. A
  trailing `…` means there is more that is not shown.
- When the agent asks you questions (Claude's `AskUserQuestion`), `a`
  answers them one at a time: each question is shown with its options
  numbered. Type a number, several like `1,3` where the question takes more
  than one, or your own answer. The session is allowed with your answers;
  `d` denies it as any request.
- If `claude` dies with a non-zero status the session starts it again with
  `--resume`, up to three times in a row, and keeps its log and its
  permission mode. Another agent is started again the same way and asked to
  take its session up; one that cannot starts a new conversation, and the
  log says so. After a fourth failure, or when `claude` exits by itself,
  the session is `exited` and is not resumed again.
- Closing a session closes the port and sends SIGTERM, so `claude` stops the
  commands it started.

### pi

pi asks before nothing: it runs every tool call its model makes. shikisha
starts it with an extension of its own, the gate (`shikisha_pi:source/0`),
written beside the socket as `<socket>.pi-gate.ts` and loaded with `-e`.
The gate lets `read`, `grep`, `find` and `ls` run inside the session's
directory and asks you for every other call, and for those four outside it,
as a permission request like any other. shikisha sends pi no prompt until
pi lists the gate's command from that file; a pi without it says so in the
log each time you send something, and runs nothing.

- The one mode is `ask`: the gate.
- A denial carries no reason; pi tells its model that the operator did not
  allow the call.
- A dialog of another extension of yours is cancelled with a line in the
  log, and a notification is logged.
- An interrupt cancels the question that waits, then the run.
- A conversation is taken up again by its id (`--session-id`). Where pi no
  longer has it, it starts a new one under the same id, and the log says so.
- pi loads its other extensions, skills and context files as usual: those
  are yours to set in pi.

To use it with Berget Code: install pi, then `pi install
npm:@bergetai/pi-provider`, start `pi` once and sign in with `/login` →
"Use a subscription" → "Berget AI". Models are named `berget/<id>`.

## Models

`claude` takes any model `--model` names. opencode, vibe and pi can be switched to
a model of any provider they know, some of them served where you did not mean
to send your code, so they take only a model you list for them, and none by
default:

```sh
export SHIKISHA_OPENCODE_MODELS="berget/zai-org/GLM-5.3-Flash,berget/moonshotai/Kimi-K3.1-Pro"
export SHIKISHA_VIBE_MODELS="mistral-5-0-flash,mistral-large-4-0"
export SHIKISHA_PI_MODELS="berget/moonshotai/Kimi-K3.1-Pro"
```

or in `~/.config/shikisha/config.json`, which also pairs models for flows
by size (see [docs/flows.md](docs/flows.md#roles-models-and-sizes)):

```json
{
  "models": {"opencode": ["berget/moonshotai/Kimi-K3.1-Pro"]},
  "flows": {
    "small": {"author": "opencode:berget/deepseek-ai/DeepSeek-V4.1-Flash-1214",
              "reviewer": "vibe:mistral-medium-latest"},
    "large": {"author": "opencode:berget/moonshotai/Kimi-K3.1-Pro",
              "reviewer": "vibe:mistral-large-4-0"}
  }
}
```

The daemon reads both when it starts, and the file again on `shikisha
reload`. A model a flow pair names may be given to its agent. A session is
switched once the agent has opened it and before its first prompt runs; it
shows the model the agent reports until the agent has taken the new one. An
agent that refuses the model runs none of the prompts that waited for it.
After a restart the session asks for the model that was picked again.

### MCP servers

The same file may list MCP servers for a conductor's ACP session:

```json
{"mcp": [{"name": "kanpan", "command": "/home/you/.local/bin/kanpan", "args": ["mcp"]}]}
```

- Only a conductor's session on an agent that speaks the Agent Client
  Protocol (`vibe` or `opencode`) gets them, in config order before
  shikisha's own `shikisha mcp FLOW` server. Claude and pi conductors,
  helpers and every other session get none.
- An entry has exactly `name`, `command` and `args`, all required. `name` is
  1 to 64 bytes of `[a-z0-9_-]` with no leading `-`, unique across entries,
  and not `shikisha`, which is reserved for the daemon's own server. `command`
  is an absolute path of at most 4096 bytes, valid UTF-8, with no control
  bytes and no trailing `/`. `args` is at most 16 strings, each valid UTF-8
  and at most 4096 bytes without a NUL byte; an empty list is allowed. Any
  other key, `env` included, skips the entry. At most 8 entries; a wrong
  entry is skipped with a warning naming it, never its command or arguments.
- The list is read when the daemon starts and again on `shikisha reload`; a
  running session keeps what it started with, while a session started or
  restarted afterwards gets the current list. A missing, unreadable or
  broken config file, or one without `mcp`, leaves no configured servers.
- To roll out the kanpan server, add the entry above by hand, keep the file
  owned by the user the daemon runs as and not group or other writable, then
  run `shikisha reload` or restart the daemon. Flows and agents never write
  the config file.

## Admission

A new session is refused when `max_sessions` are live or when less than
`min_free_mb` of memory is available. Every `claude` process is a Node process
of a few hundred MB; the limits exist so a burst of sessions cannot freeze the
machine.

```erlang
{shikisha, [
    {claude_cmd, ["claude"]},
    {opencode_cmd, ["opencode", "acp"]},
    {vibe_cmd, ["vibe-acp"]},
    {pi_cmd, ["pi"]},
    {max_sessions, 4},
    {min_free_mb, 1500}
]}
```

`SHIKISHA_CLAUDE`, `SHIKISHA_OPENCODE`, `SHIKISHA_VIBE` and `SHIKISHA_PI`
override the four commands for the daemon. `SHIKISHA_MAX_SESSIONS` and `SHIKISHA_MIN_FREE_MB`
override the two limits; a value that is not a whole number (or, for
`SHIKISHA_MAX_SESSIONS`, below 1) is ignored and logged. The daemon reads them
from the environment of the `shikisha` that starts it, so they take effect at
its next start and a later `SHIKISHA_MAX_SESSIONS=8 shikisha new` changes
nothing. `SHIKISHA_MIN_FREE_MB=0` turns
the memory check off.

### Budget

`SHIKISHA_BUDGET_TURNS` and `SHIKISHA_BUDGET_USD` (whole dollars) give every
session a budget. Neither is set by default, so there is no budget. They are
read when the daemon starts, like the limits above.

The budget is checked when a turn ends, since that is when the CLI reports
its turns and cost. A turn that is running is never cut short. Once a session
has spent its budget, its row says `budget` and it takes no new message until
you renew it with `C` in the console or `shikisha renew ID`. A message from a
script is refused the same way. Renewing counts the budget again from that
point.

A session resumed after a daemon restart counts its budget from the restart.

### Starting over

A long conversation carries everything that happened in it, including where
it went off course. `F` in the console, or `shikisha fresh ID`, starts the
session over:

1. The session is asked for a handoff: the goal, what is done, what is left,
   what did not work and what the next session must know. Its row says
   `handoff` while it writes it.
2. When that turn ends, its CLI is stopped with what it started, and a new
   conversation is opened in the same directory and mode. The handoff is its
   first prompt.

The session keeps its id, title and log; a line marks where the new
conversation begins. Its budget counts from there. It only starts over when
it is your turn, and the turn that writes the handoff runs even when the
budget is spent. If that turn fails or is interrupted, the session goes on
in the old conversation.

## Privacy

Sessions run your own `claude` with your own login and settings. shikisha
stores three things, all readable only by you:

- An operational log in the user log directory: session ids and exit
  statuses, no conversation content. When a process crashes, the log records
  where and why, not what the session said.
- The list of open sessions, in a file beside the socket
  (`~/.cache/shikisha/run/sock.sessions`), so they can be resumed. Per session
  it holds the id `claude` gave it, the directory, the model, the permission
  mode, turns, cost and the title. The title is the first line of your first
  prompt, cut at 200 characters.
- The log of each of those sessions as the console shows it, in a directory
  beside the socket (`~/.cache/shikisha/run/sock.logs/<id>`), so that a
  resumed session shows what it said before. This is conversation text: your
  prompts, the answers and what the tools gave back, which can hold anything
  a tool read, secrets included. It is deleted when the session is closed or
  its CLI exits for good, and `shikisha stop --forget` deletes all of them.
  A session started with extra arguments is never saved, and neither is its
  log. The conversation itself is also kept by `claude`, as for any session
  you run without shikisha.

## Tests

```sh
rebar3 eunit
rebar3 ct
SHIKISHA_LIVE=1 rebar3 ct --suite=test/shikisha_live_SUITE
```

`rebar3 ct` runs against a fake `claude`. The live suite runs seven short
prompts through the real CLI and uses your account.

## Licence

Apache-2.0.
