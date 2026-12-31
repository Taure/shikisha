# shikisha

Supervised Claude Code sessions with a terminal console. One `gen_statem` per
session, each owning one `claude -p` process over a port that speaks
`stream-json` in both directions. The sessions run in a background daemon; the
console is a client that attaches over a unix socket and can detach.

## Layout

- `shikisha_proto`: pure. Decodes one output line into an event and encodes
  the lines written to stdin (user message, permission answer, interrupt).
- `shikisha_driver`: the behaviour between a session and the CLI it runs:
  the arguments to start or resume it, what a line of its output means, and
  what to write to it. Also the closed set of agents and their modules.
- `shikisha_claude`: the driver for `claude -p`. The wire format itself is
  `shikisha_proto`.
- `shikisha_acp`: the driver for an agent that speaks the Agent Client
  Protocol, JSON-RPC over stdio: `opencode acp` and `vibe-acp`. Keeps the
  handshake, the prompts that wait for the agent, the text it streams and
  the requests it has open.
- `shikisha_pi`: the driver for `pi --mode rpc`: JSON commands and
  records, one a line. Starts pi with the gate (`source/0`, written
  beside the socket by `install/0`), turns the gate's `confirm` into a
  permission request, and sends no prompt until pi lists the gate.
- `shikisha_sandbox`: the box pi's commands run in (`docs/adr/0001-sandbox.md`):
  `bwrap` built from an allow list, no network, only the session's directory
  written and the repository read only. `box/3` decides at each spawn whether a
  session gets one and what the operator's standing order lets through;
  `check/1` proves for each box that the network, `/mnt` and the host's
  sockets stay out.
- `shikisha_session`: the state machine. Owns the port, the log and the
  pending permission requests, and reaches the CLI only through its driver.
  Restarts the CLI with the driver's resume arguments when it dies. Starts
  over on `fresh`: the agent writes a handoff, and a new conversation is
  opened with it as the first prompt.
- `shikisha_reap`: stops a CLI and the processes under it, found with `ps`
  while the CLI still runs: `TERM` to all, `KILL` to what is left after two
  seconds. A process is known by its pid and start time. On an interrupt
  it watches for ten seconds for a process that was under the CLI and was
  dropped to another parent, and stops it the same way.
- `shikisha_fleet`: registry (id to pid) and admission. Rebuilds itself from
  `shikisha_session_sup` when it restarts.
- `shikisha_admission`: pure limits check, and the free memory from
  `/proc/meminfo` on Linux and `vm_stat` on macOS.
- `shikisha_store`: the saved sessions file beside the socket. Encodes,
  decodes and validates entries; the fleet is the only one that writes it and
  resumes what it holds when the daemon starts. `shikisha stop --forget`
  deletes it, and the flows file, when no daemon runs.
- `shikisha_history`: the log of a session on disk, one file per session in
  a directory beside the socket, so that a resumed session shows what it
  wrote before the daemon restarted. The session writes its own a second
  after new lines and when it stops; the fleet deletes it with the session.
- `shikisha_markdown`: pure. Turns the markdown of one assistant text block
  into styled lines. A table gets aligned columns; it is not cut to the
  frame, so a row wider than the frame wraps.
- `shikisha_highlight`: pure. Styles one line of a fenced code block by
  language: comments, strings, numbers, keywords. A lexer, not a parser.
- `shikisha_screen`: pure. Key parsing, the key-to-action reducer and the
  frame as a list of lines, each a list of `{Styles, Text}` spans. `seek/3`
  runs before each frame and settles what needs the log and the size: where
  a search stands, where the log is read, how far a request view can scroll.
- `shikisha_width`: pure. Terminal columns of text, and cutting, padding and
  tailing by columns. Every width in `shikisha_screen` goes through it. It
  counts too many columns for a cluster before it counts too few.
- `shikisha_server`: daemon only, started when the `socket` env is set. Owns
  the listening unix socket, counts attached consoles and decides when the
  daemon is done (`wait/0` returns).
- `shikisha_conn`: one process per connection. Decodes a request, calls
  `shikisha`, forwards session events. The request set is closed.
- `shikisha_reload`: loads the modules that changed in the daemon's own
  escript, with the processes that keep state held still, then has them carry
  their state over through `code_change`.
- `shikisha_client`: the console's end of the socket.
- `shikisha_log`: pure. The logger filter for the daemon's log file. Reduces
  OTP crash and supervisor reports to the process, the error and the stack.
- `shikisha_tui`: raw-mode terminal process. Reads keys, runs the reducer,
  performs the actions through `shikisha_client`, paints the frame.
- `shikisha_flow`: one `gen_statem` per flow (`docs/flows.md`), of kind
  `plan`, `build`, `task` (a build without a reviewer) or `conduct` (a
  session that proposes flows). Opens its sessions through the fleet, gives each step a
  prompt that names the file to write, reads that file and the verdict line,
  and waits at the gate for the operator. It never answers a permission
  request.
- `shikisha_flow_git`: the `git` a build runs: the worktree beside the
  repository from the remote's default branch after a fetch that must
  succeed (`main` or `master` without a remote, never the checked-out
  branch; keep `remote_test_` passing), the detached worktree a plan reads
  at the same commit (`snapshot/2`), where a checkout stands for the
  conductor (`standing/1`), the diff for the
  reviewer, and the push of a flow's own `flow/` branch on approve,
  never with force.
- `shikisha_flow_gh`: the `gh` a landing runs (`docs/flows.md`): the
  checks of a pull request, whether it is open and merges, the merge, and
  `gh pr create` for a flow's branch on approve.
- `shikisha_flow_file`: the files of a flow: the directory the agents write
  in the worktree, the flow's own directory under the data directory where
  everything the daemon writes goes and what it read of an agent's files
  is kept, reading what an agent wrote trusting nothing, `events.jsonl`,
  and `.shikisha/` in the repository's exclude file, found without running
  `git`.
- `shikisha_flows`: registry of flows (id to pid); `shikisha_flow_sup`
  supervises them. The only writer of the flows file: a flow sends its own
  entry, and the registry resumes what the file holds when the daemon
  starts.
- `shikisha_flow_store`: the saved flows file beside the socket
  (`<socket>.flows`). Encodes, decodes and validates entries.
- `shikisha_orders`: pure. Standing orders (`docs/adr/0002-standing-orders.md`)
  read from the config: which builds they cover, the paths they protect,
  and the severity a review owns to.
- `shikisha_config`: the config file, read when the daemon starts and on
  reload: the models each agent may be given, the agent and model of each
  flow role for a plan and for a build of each size, model families, the
  sandbox's standing order, the standing orders of flows, the `mcp` servers
  a conductor's ACP session gets and the `notify` command.
- `shikisha_notify`: daemon only. Watches sessions and flows, and runs the
  `notify` command when a request or a gate comes to wait on the operator
  that was not waiting at the last look (`shikisha_screen:entries/1`).
- `shikisha_mcp`: `shikisha mcp FLOW`, the MCP server (madoguchi, stdio) a
  conductor's agent starts, and `servers/2`, the entries the session gives
  its driver: the operator's configured servers for a conductor's ACP
  agent, then shikisha's own. One module per tool, `shikisha_mcp_*`, each a
  request over the socket.
- `shikisha_notes`: the conductor's memory beside the config file: the
  operator's `conductor.md` (read only) and `notes.md`, which the daemon
  alone writes, one change at a time.
- `shikisha_cli`: pure. The commands for scripts: turns the arguments into a
  command, the command into one request, and the reply into what is printed.
- `shikisha`: public API and the escript entry point: `shikisha` attaches and
  starts the daemon if needed, `shikisha daemon`, `shikisha stop`,
  `shikisha reload`, and the commands of `shikisha_cli`.

## Rules

- One runtime dependency, madoguchi, for `shikisha mcp` alone; nothing else
  may call it. The console ships as one escript.
- Never commit captured output of the real CLI. It carries session ids, local
  paths and account rate-limit data. Tests use
  `test/shikisha_SUITE_data/fake_claude`, `fake_acp` beside it for an
  agent of `shikisha_acp`, and `fake_pi` for pi.
- Text from a session reaches the terminal only through
  `shikisha_screen:frame/3`, through `shikisha_screen:transcript/3` for the
  log written into the scrollback by `o`, or through `shikisha_screen:safe/1`
  for a command that prints without a frame. All three strip control
  characters, and `safe/1` also the format characters and line separators.
  Do not write session text to the terminal any other way, and never to a
  file for a pager to read. Keep `ls_unsafe_test`, `show_unsafe_test`,
  `transcript_unsafe_test` and `safe_test_` passing.
- The commands for scripts never start a daemon and never go around
  `shikisha_conn`: a command is one request from the closed set. A reply
  they cannot read is an error with exit status 1, never a crash. Keep
  `shell` and `shell_stranger` passing: they hold the exit statuses and what
  goes to stdout and stderr.
- An answer to a permission request names the request, in the session, over
  the socket, in the console and in the shell, and only the oldest request
  of a session is answered. Never add a way to answer "whatever waits". Keep
  `two_requests`, `answers` and `answer_names_the_request_test` passing.
- Questions of `AskUserQuestion` are answered by allowing that request with
  the operator's answers in its `answers` field and nothing else changed.
  `shikisha_proto:questions/2` reads them trusting nothing (at most four,
  eight options each, text only) and `shikisha_proto:answered/3` takes only
  one answer to each question asked. The session checks it, not the
  console. Keep `questions`, `questions_refused_test`, `answered_test` and
  the live `questions` passing.
- Styling is a list of atoms on a span, turned into escape codes only in
  `shikisha_screen:paint/1`. Never put an escape sequence in span text.
- A session must never leave a `claude` process behind, nor a process under
  it. A session stops its CLI only through `shikisha_reap`, which kills a
  pid only while it has the start time it had when it was found. A process
  the CLI started that has already left it is not found, except one it
  drops on an interrupt: what the CLI still holds is never touched there.
  `stop_kills`, `stop_reaps`, `interrupt_drops`, `fresh`, the `shikisha_reap_tests`
  and the live `stop` and `interrupt` cases cover this; keep them passing.
- A change to the wire format goes into `shikisha_proto` and the fake together,
  then is confirmed with the live suite.
- The socket is the only way into the daemon and file permissions are its only
  guard: no TCP listener, no Erlang distribution. Requests are matched in
  `shikisha_conn:handle/1`; never `apply` what a peer sent, and bump
  `shikisha_conn:version/0` when a request or reply changes shape.
- A driver is the wire format and nothing else: it never opens a port,
  sends a message or decides from the clock, so it is tested without a
  process. The session never names a CLI's flags or JSON; that is the
  driver's. The agents are the closed set in `shikisha_driver:module/1`: a
  name from a peer is matched there, never applied.
- A driver may write without being asked, but it never grants a request for
  permission by itself: that is written only in its `allow/2`, for the
  request an operator named. The one other answer is the operator's
  standing order (`docs/adr/0001-sandbox.md`): read only from the config
  file's `sandbox`, given to pi's gate in its arguments when the CLI is
  spawned, never from a peer, a flow or an agent, and only for `bash` run in
  a box that passed `check/1` and for edits, run in that box, inside the
  session's directory but for files that load by themselves. Without the box the gate asks for
  everything. Keep `box_test` of `shikisha_pi_tests`, the
  `shikisha_sandbox_tests` and `sandbox_test` passing. No driver has a mode in `modes/1` that answers
  every request. Keep `never_grants_test_` and `modes_test_` of
  `shikisha_driver_tests` passing; a new driver gets a clause there.
- A session keeps the state of its driver. A change to its shape comes with
  the driver's `code_change/1`, and `shikisha_reload` holds the sessions for
  a new driver as it does for a new `shikisha_session`. Keep `driven`,
  `driven_interrupt` and the driver step of `reload_carries` passing.
- The permission modes an operator can set are the `modes/1` of the driver
  of the session's agent, asked through `shikisha_driver:modes/1` by the
  fleet, the store, the session and the console alike. For `claude` that is
  `shikisha_proto:modes/0`, and `bypassPermissions` and `dontAsk` stay out
  of it. The mode shown is the one the CLI reports, never the one that was
  asked for.
- The modes of an agent of `shikisha_acp` are the agent's own, and some of
  them answer requests by themselves. `modes/1` holds, for each agent, only
  those that are known to ask: for `vibe` the one it starts in, `ask` and
  `smart-approve` (a classifier that still asks, as claude's `auto` does;
  its `auto-approve` never), for `opencode` none until it has been run. A mode outside that list is
  never written, and a prompt waits for the answer to `session/set_mode`: it
  does not run in a mode that asks less. The mode such a session asks for
  after a restart is the one the operator picked, never one the agent opened
  in or moved itself to: only a driver whose `follows/0` is true goes back
  to the reported mode, and that is `claude` alone. Keep `mode_test`,
  `mode_at_start_test`, `follows_test_`, `acp_mode`, `acp_mode_kept` and
  `acp_mode_refused` passing. A request is
  allowed with the agent's `allow_once` option only. Its `allow_always` is
  never written, and a request without `allow_once` is refused in `decode/2`.
  Keep `unanswerable_test_`, `permission_test` and `acp_refusals` passing.
- The name of a request of such an agent is made in `shikisha_acp` and never
  used twice. The agent's own id goes back as it came and is never the name:
  the agent may use it again for another call. A request that comes when no
  prompt is at work is refused, and so are both requests of an id that is
  open twice. Keep `reuse_test` and `twice_test` passing.
- Nothing is sent to such an agent between the call that opens its session
  and the answer to it: `session` is set by that answer and by nothing else.
  Keep `setup_first_test` and `acp_late` passing.
- A conversation is given up for a new one only when the agent says it does
  not have it or cannot take one up. Any other failure keeps it. Keep
  `renew_test_` and `resume_error_test` passing.
- The stderr of a CLI is read with its output or closed, never inherited:
  it would reach the terminal the daemon was started from. Keep `acp_stderr`
  passing.
- A number a CLI gives for money goes through `shikisha_proto:cost/1` before
  it is kept, a count of tokens through `shikisha_proto:count/1`, and a
  session id of an agent through `shikisha_store:opaque/1`.
  One line of a CLI is held up to 16 MB and left out beyond that. Keep
  `cost_test_`, `opaque_test_` and `acp_long_line` passing.
- An agent of `shikisha_acp` is given a model only when it is listed for it
  (`shikisha_driver:models/1`, from `SHIKISHA_OPENCODE_MODELS` and
  `SHIKISHA_VIBE_MODELS`), none by default: such an agent also knows models
  served by providers the operator did not choose. The fleet refuses
  another with `invalid_model`, and the store and the session drop one
  that is no longer listed. The model is set with
  `session/set_config_option` once the session is open, and a prompt waits
  for the answer; a refusal drops the prompts that waited, and the next
  prompt asks for the model again first: none runs on a model nobody
  picked. A flow gives a step whose prompt was dropped (`ended` of the
  session's info) once more, then fails with `step_dropped`. The model shown
  is the one the agent reports, and the one asked for after a restart is
  the one picked (`chosen`). Keep `model_test`, `model_refused_test`,
  `models_test`, `acp_model`, `acp_model_refused`, `acp_model_late` and
  `flow_dropped` passing.
- The config file (`shikisha_config`, `~/.config/shikisha/config.json`) is
  read with OTP `json`, never `file:consult/1`: a regular file of at most
  64 KB, agents matched through `shikisha_driver:agent/1`, models through
  `shikisha_driver:named/1`, and nothing in it made an atom. A file it
  cannot read is left out whole. A flow pair of one model family is left
  out; family is read from the model's name, not its host. Its `mcp` key
  lists at most 8 entries of exactly `name`, `command` and `args`, each
  checked by `mcp_entry/1`: `name` is 1 to 64 bytes of `[a-z0-9_-]`, unique
  and not the reserved `shikisha`, `command` an absolute path of at most
  4096 bytes without control bytes or a trailing `/`, and `args` at most 16
  strings of at most 4096 bytes; a bad entry is skipped by name only in the
  warning. `take/1` sets `mcp_servers` and `revoked/0` clears it
  fail-closed. Keep the `shikisha_config_tests` passing.
- The size of a flow comes only from the exact lines `SIZE: small|medium|
  large` (`shikisha_flow:sized/1`) and from the operator, and only picks a
  pair the config sets: no model name is ever taken from what an agent
  writes. Keep `sized_test_`, `pairs_test` and `flow_sizes` passing.
- A conductor's proposal (`shikisha_flow:proposal/1`) is read trusting
  nothing: `KIND` and `SIZE` from closed sets, a one-line `TITLE` without
  control characters, an optional one-line `REPO`, a spec. The repository
  is checked by `shikisha_flow_git:repository/2` when the proposal is read
  and again when it is started: under the conductor's directory, read
  lexically, and in a git repository; the child flow starts there and
  nowhere else. Keep `repository_test_` and `flow_conduct_repo` passing.
  Approving starts only the text the operator
  saw at the gate (its sha256 is `seen`); one written since is refused with
  `proposal_changed`. The size only picks a pair of the config. A child flow
  is started through `shikisha_flows`, a build from a spec and a flow with
  a `parent` only by `child/1`, which no peer reaches: `start/1` drops
  both. Keep `proposal_test_`,
  `conductor_test` and `flow_conduct` passing.
- Only a conductor's session is given MCP servers, and only on an ACP
  agent (`shikisha_driver:module/1` returning `shikisha_acp`, today `vibe`
  and `opencode`), through the `conductor` mark a flow sets and no peer can
  (`shikisha_conn` passes `owner`, never `conductor`; `shikisha_mcp_open`
  reads only `agent` and `model`): the operator's configured list in config order, then shikisha's
  own (`shikisha mcp FLOW`). The list is read from the config only, re-read
  at every spawn, and cleared fail-closed when the file is missing or
  unreadable, so a reload affects only sessions started or restarted after
  it; helpers and every other session get none. Its tools are requests of
  the closed set and never answer a permission request, decide at a gate,
  renew or stop: keep `tools_test` of `shikisha_mcp_tests` listing them.
  `send`, `title` and `close` act only on a session whose `owner` is the
  conductor's flow, and `open` only at or under its directory
  (`shikisha_flow_git:place/2`). Nothing but MCP reaches stdout in
  `shikisha mcp`. Keep `conductor_tools` and `conductor_boundary` passing,
  and the `shikisha_mcp_tests` passing.
- `conductor.md` is the operator's and nothing in shikisha writes it. A
  note is one line of valid text of at most 300 bytes, at most 50 of them,
  read back trusting nothing (`shikisha_flow_file:read/1`); a conductor's
  prompt marks notes as its own and below the rules. Keep the
  `shikisha_notes_tests` passing.
- A flow merges a pull request only on the operator's `merge` (`M`, never
  `m`, which switches a session's mode in the list), only
  from a gate whose checks passed or reported none, and only by running
  `gh pr merge` itself; `approve` never merges. The one other merge is a
  standing order's, below. A URL reaches `gh` only
  when `shikisha_flow_gh:pr/1` takes it, on every call, so a flows file
  cannot hand `gh` a flag. `gh` is found as an agent's CLI is (`gh_cmd`)
  and run with `shikisha_admission:exited/4`, from `/`. Keep `pr_test_`,
  `landing_gate_test` and `flow_land` passing.
- The daemon, not an agent, pushes and opens a flow's pull request, and
  only after the operator's `approve` or a standing order's: `git push`
  of a branch named `flow/` and nothing else, never with force, then `gh pr create` with the
  title read from the reports (never one that starts with `-`) and the body
  in `pr.md`. The flow, not the author, commits what an author leaves
  when its step ends (`shikisha_flow_git:commit/2`, hooks off), never
  with a gitlink in the index: git runs a nested repository's own settings
  to see whether it is dirty; a failed commit takes the index back to
  `HEAD`. A send-back of an open pull request comes to the gate with its
  diff and is pushed only on approve. The gate's diff is of commits, and
  the push only of the commit it showed (`push/3`); no diff, or a
  `commit_failed` gate, cannot be approved. `gh pr create` runs from `/`
  with `--repo`. An author that
  changed nothing gets a `no_changes` gate and no pull request. Keep
  `branch_test_`, `opened_test_`, `commit_test`, `nested_test`,
  `gitlink_test`, `flood_test`, `shown_test`, `flow_ship` and `flow_land`
  passing.
- A standing order (`docs/adr/0002-standing-orders.md`) is read only from
  the config file's `orders`, never from a peer, a flow or an agent, and
  runs out within 30 days; a config that is gone or cannot be read revokes
  them all. It approves only an `accepted` build with no pull request yet,
  whose kept review ends with `HIGHEST <nonce>:` (the nonce of the
  reviewer's prompt) saying nothing above medium and tags nothing worse,
  and whose shown commit changes at most 25 paths in a diff of at most
  128 KB, no gitlink or link, and no protected path; it merges only a pull
  request it opened, and only one whose `acts` has `merge` (an order of
  `["ship"]` stops at the pull request), only from `green`, only after its
  veto window, only at the commit shown (`--match-head-commit`), and only
  if it still covers the flow then. Paths with a part starting with `.`, files a tool loads by
  itself (`shikisha_sandbox:loaded/0` among them), `docs/adr/`,
  `_checkouts/`, `_build/` and `deps/` are protected whatever the order
  says, compared without case. A hold, any decision of the operator's at a
  gate, or a daemon restart takes the flow out of every order for good.
  The repository is read when the flow starts, never from the worktree.
  Keep the `shikisha_orders_tests`, `names_test` and `flow_ordered`
  passing.
- A box is an allow list, never `--ro-bind / /`: no `/mnt` (`cmd.exe` on
  WSL), `/run` or `/var` (docker and session-bus sockets), home only for the
  toolchains, git's settings and the rebar3 cache, read only,
  `--unshare-all`, so no network, and `--clearenv`. A box writes nothing
  of a repository, a checkout's `.git` or a worktree's repository: git
  trusts a loose object whose content does not match its name. The files
  of the session's directory that load by themselves stay read only too.
  Every path is
  read with its links followed (`real/1`), a worktree's git directories
  only when they agree with one another (`git/1`), and nothing above home
  or a toolchain, nor what holds a socket, is written (`safe/1`): what a
  session writes never widens its next box. A source the box can write is
  mounted only if it was there when the box was worked out, never a link
  and never with `-try`. The directory is the top of a repository with no
  other one under it. Each box is checked before it is given. Keep
  `safe_test`, `git_test`, `written_test`, `mounted_test_` and the live
  `worktree_test_` passing. A conductor never gets one: its MCP server needs the socket. A build
  fetches its dependencies (`shikisha_flow_git:deps/1`) before its author
  starts, outside the box, from the worktree as it came from the remote.
- The daemon's git ignores replace refs, hooks and an fsmonitor
  (`?HARDENED` in `shikisha_flow_git`), and a flow's branch is pushed only
  when `HEAD` is that branch and nothing tracked is uncommitted, so that
  what is pushed is what the reviewer's diff showed.
- The gate runs `bash`, `write` and `edit` in the box, one at a time, and
  gives the box up when those tools are not its own. An edit the operator
  allows runs in the box as well. A path the gate checks is read as pi
  reads it: `~` and a `file:` URL always ask.
- pi runs every call it is given. A session of pi is started only with the
  gate written by `shikisha_pi:install/0` (the fleet does it before pi
  starts, and refuses the session without a place for it), and given no
  prompt until `get_commands` lists `shikisha-gate` from that very file.
  Only the gate's `confirm`, while a prompt is at work, becomes a request;
  every other dialog is cancelled. A pi session id becomes `--session-id`
  and is checked with `shikisha_store:argument/1`. Keep `ungated_test_`,
  `refusals_test`, `opaque_test` and `pi_ungated` passing.
- A request of an agent that is not a permission request is answered with
  an error: the driver declares no client capabilities, so it reads no file
  and runs no terminal for an agent. Keep `other_requests_test` passing.
- The agent of a session is a name until `shikisha_driver:agent/1` matches
  it, in the fleet for a new session and in the store for a saved one. No
  name from a peer or a file is made into an atom or a module.
- A paste is text, never keys. `shikisha_screen:keys/1` turns a bracketed
  paste into one `{paste, Text}` key and the reducer ignores it outside an
  input line. A paste too long to keep is skipped to its end, not read as
  keys, and so is one whose end does not come within a gap. Nothing held
  waits without a timer: a paste start cut short is an Esc and keys when it
  runs out. Keep `paste_test`, `read_overflow_test`, `read_held_start_test`
  and `read_unfinished_paste_test` passing.
- A key acts on a session only where the operator sees that session's log or
  request. The key that closes the help list does nothing else, and in the
  request view only `a`, `d` and `D` reach the session. Keep `help_test` and
  `view_test` passing. The read that brings the console back from the
  scrollback is that key alone, and what was typed while the log was out is
  dropped; the console smoke test presses Alt+a there.
- An entry of the inbox (`w`) is picked by what it is, `{request, Id}`,
  `{turn, Id}`, `{gate, Flow}` or `{slot, Flow}` (a flow waiting for a
  session, which can only be read or rejected), and a key there acts only
  on the entry picked in the last frame. A session's request is answered in that
  session's view, never from the inbox. Keep `inbox_test` and
  `inbox_pick_test` passing. `b` (approve and build) acts only on a plan
  flow, in the console and in `shikisha:build/1` alike: on a build it
  would ship. Keep `approve_build_test` and `flow_approve_build` passing.
- A file of a flow is served by its name only when that name is among the
  files the flow has read itself, and is read again with
  `shikisha_flow_file:read/1`. A name from a peer is never joined to a path
  before that check. Keep the file checks of `flow_accept` passing.
- The flows file holds a flow's state, ids, paths, names, counters and the
  prompt of the step at work, never a file's text. `shikisha_flow_store`
  trusts nothing in it: names from closed sets, agents through
  `shikisha_driver:agent/1`, absolute paths, a step's file inside the flow's
  directory with a flow's file name, numbers in range, at most 64 entries in
  a regular file of at most 1 MB. A file it cannot read is moved to `.bad`.
  `shikisha_flows` takes an entry only from the process of that flow, and
  `resume` is never among the options a peer can give. Keep the
  `shikisha_flow_store_tests`, `flow_restart` and `flow_resume_step`
  passing.
- The request view is of one request, named by its id in the mode. It closes
  when that request is no longer the oldest of the selected session, and a
  key pressed before it closed answers nothing. Keep
  `view_of_one_request_test` passing.
- The terminal does not wrap (`?7l`), so a row that is wider than the frame
  loses its end unseen. A width from `shikisha_width` may be too large, never
  too small, and the request view says where it ends and writes long runs of
  blanks out. Keep `view_blanks_test` and `view_wide_cluster_test_` passing.
- The log wraps a line at a word, with an indent read from the line's text
  (`hang/2`), never its spans: `height/2` counts rows before a search marks
  the line and the body draws them after. Keep `wrap_search_test` passing.
- A log entry is a line, or a line marked `{prompt, Line}`,
  `{detail, Line}` or `{said, Line}` (`shikisha_screen:entry()`). `said`
  is what the agent says; the console marks the first line of it with `✦`. A driver gives what a tool
  returned as detail through `shikisha_proto:gave/2`, which bounds it; the
  console hides detail until `t`. `{log, Id}` answers the lines without
  detail and without marks, as a script reads them. Every line of what the
  operator sent is marked `prompt`; the console draws those on a band
  (`shade`, only ever added in `shikisha_screen`, never kept in a log), and
  `{`/`}` stop once for the lines of one prompt. Keep `details_test`,
  `prompt_hop_test`, `prompt_lines_hop_test`, `band_test`, `gave_test` and
  `details` passing.
- The log is read at a line, by the number it got when the session wrote it,
  never at a count of rows from the end: what arrives or is dropped does not
  move what the operator reads. The console asks for the lines after the ones
  it has (`{log, Id, Since}`). Keep `scroll_test` and `numbered` passing.
- What is typed in a search is text, never a pattern: `pattern/1` in
  `shikisha_screen` escapes it before it is compiled.
- Console and daemon are two BEAMs. Anything the console shows comes from a
  reply, including the clock (`status` carries the daemon's `now`).
- Session text never reaches the log. Log maps of ids and statuses only; crash
  reports go through `shikisha_log:terse/2`, and `quiet_crash` checks it.
- The sessions file holds ids, directories, modes, counters and the title,
  never log lines. `shikisha_store:decode/1` trusts nothing in it: a session
  id or model that could read as a flag of `claude` is refused, a mode
  outside the modes of the agent's driver is dropped, and an entry whose
  agent is no agent is no session. Keep `no_flags_test_`, `modes_test_` and
  `agents_test_` passing.
  `shikisha_store:load/1` opens only a regular file of at most 1 MB and
  takes at most 64 entries, with counters and cost inside a real range. A
  file it cannot read is moved to `.bad` by the fleet, never written over.
  Keep `unreadable_test`, `numbers_test_` and `damaged_file` passing.
- The log of a session on disk is read back trusting nothing:
  `shikisha_history:load/1` opens only a regular file of at most 32 MB,
  decodes each frame with `binary_to_term(_, [safe])` and keeps an entry only
  if it is spans of styles `shikisha_screen:style/1` knows and binary text.
  It stops at the first frame that is not one. Its directory is 0700 and its
  files 0600. A session keeps one only when the daemon would resume it: not
  without a socket and not with `args`. Keep the `shikisha_history_tests`
  and the log checks of `restart`, `stop_keeps` and `forgotten` passing.
- A session leaves the sessions file only when the operator closes it, its
  `claude` exits for good, its process dies, or its directory is gone when
  the daemon starts, and its log on disk goes with it. A log no saved or
  running session owns is deleted when the daemon starts. A sessions file
  that cannot be read is moved to `.bad` with the logs beside it, so that a
  new session does not write over the log of an old one with the same id. Stopping the daemon keeps it. A session
  started with `args` is never in the file: they are not saved, and a
  session resumed without them would not be the same one.
- A budget is looked at when a turn ends and never cuts one short: the CLI
  gives its turns and cost only in its result. A session over it refuses
  `send` with `over_budget` until `renew`, from the console and a script
  alike, and `renew` counts from there. The budget comes from the daemon's
  environment and is not in the sessions file. Keep `budget` and
  `over_test_` passing.
- The bare `shutdown` request closes every session, as the console that
  sends it says. Only `{shutdown, keep}` keeps them.
- Text from a caller is checked with `shikisha_proto:valid/1` before it is
  encoded, in the fleet for a new session and in the session for `send` and
  `deny`. A bad value is an `invalid_text` error, never a crash.
- A test that starts a plan or build flow gives it a real repository
  (`git_repo/2`, `repo/2`) or a directory outside the checkout the suites
  run from: git looks up from a directory that is in no repository, finds
  that checkout, and the flow makes worktrees of it beside it.
- Never run the console against the default socket from a test or a script.
  Set `SHIKISHA_SOCKET` to a private path, as `/try` does.
- `<<"…">>` with non-ASCII text truncates code points. Use `~"…"` or a
  `/utf8` segment.
- ELP cannot parse a sigil string that ends in an escaped backslash, such as
  `~"a\\"`, and reports syntax errors for the rest of the file. Build that
  binary from parts: `<<"a", $\\>>`.
- `reload` loads from the escript the daemon was started from and from
  nowhere else. The request is the bare atom; never add a path or code to it.
  `shikisha_reload:beams/1` takes only `shikisha/ebin/shikisha*.beam` whose
  module is the file's name. Keep `beams_test` passing.
- A process that lives as long as the daemon must not stay in old code. A
  loop outside a behaviour calls itself by its full name and at least every
  few seconds: `shikisha_conn:serve/1`, `shikisha:await/0`. Never block
  forever in a local call. `reload_daemon` loads the same modules twice and
  fails if one of them does.
- A change to what a session, the fleet or the server keeps in its state
  comes with a `code_change` clause that takes the old shape.
- The swap runs in a process of its own, never in the connection that asked:
  a process that dies between suspend and resume leaves the fleet and the
  sessions held for good. Nothing is loaded unless every holder is
  suspended, and every holder is resumed whatever happened. The sessions
  are suspended before the fleet and the server, and all within two
  seconds: a console calls the fleet with a five second limit. Keep
  `reload_slow` and `reload_carries` passing.
- `shikisha_reload:beams/1` unpacks only the entries it will load, at most
  256 of them and 32 MB, from a file no larger than 64 MB that is not
  world-writable. Keep `bounded_test_` and `shared_build_test` passing.

- The `notify` command is the operator's, read only from the config file,
  which is refused when others may write it or it is not the operator's: a
  program by its full path and text arguments, never a shell. Its last two
  arguments say what waits (a session's or a flow's id) and in which
  directory, never what an agent wrote: a notification may be shown on a
  locked screen, kept in a history and read as markup. The directory goes
  through `shikisha_screen:safe/1`, loses `<`, `>` and `&`, and never starts
  with `-`. Nothing of it reaches the log: a failure is logged by its exit
  status alone. Keep `notify_test` and `load_test` of
  `shikisha_config_tests`, `message_test_` and `notify` passing.

- Linux and macOS are both supported. Nothing in `src` reads `/proc` or
  runs a command that only one of them has without a branch on `os:type/0`,
  and the suites use `kill -0`, not `/proc`, to see a process. The `console`
  job in CI runs `.github/scripts/console-smoke.sh` on both and the suites on
  macOS.
- A program the daemon runs for itself is started with
  `shikisha_admission:output/2`: by its full path and without a shell, never
  by its name with `os:cmd/1`, which would find it through PATH and the
  daemon's directory. The `kill` in `os:cmd/1` is the shell's own. Keep
  `output_test`, `output_full_path_test`, `output_bounded_test` and
  `output_hung_test_` passing.
- The directory of the socket is closed to others and owned by the user the
  daemon or console runs as: `shikisha_server:guarded/1` checks both, and a
  new directory is made under another name and renamed, so that it is never
  seen open. Keep `owned_test` and `never_open_test` passing.
- On macOS the log is under the home directory whatever `XDG_CACHE_HOME`
  says. A test or script that starts a daemon sets `HOME` as well.

## Checks

```sh
rebar3 fmt && rebar3 xref && rebar3 eunit && rebar3 ct
rebar3 dialyzer
elp eqwalize-all && elp lint
SHIKISHA_LIVE=1 rebar3 ct --suite=test/shikisha_live_SUITE
```

The live suite spends a few cents of the user's Claude usage. Run it when the
protocol or the session state machine changes, not on every edit.

`elp eqwalize-all` and `elp lint` are clean and CI keeps them so. Narrow a
type with a guard or a pattern, never with `eqwalizer:fixme`. The suites list
their exports; a helper there has no spec so that a test can pass a value the
spec forbids.
