# Console UX: scrolling, compaction, the log

Research of 2026-12-21. The question: the log view loses what you were reading
and cannot show more than one screen well. What do the best agent consoles do,
and what should shikisha do?

## Why the log is hard to read today

From the code at 440bb91:

- **The scroll position drifts.** `scroll` counts rows up from the newest row
  (`shikisha_screen:body/4`). Every new line moves what you read one row up,
  so a busy session pushes it out of view. This is the main complaint.
- **Scrolling is coarse.** `pgup` and `pgdn` move a fixed 10 rows
  (`?PAGE`). There is no top or bottom key, no half page and no mouse wheel.
  Selecting a session or sending a message resets `scroll` to 0.
- **Nothing says new output arrived.** When you are scrolled up there is no
  "N new lines below" and no visible way back to the end.
- **Old lines are dropped.** A session keeps 1000 to 2000 lines
  (`?LOG_KEEP`), then cuts back to 1000. The log starts empty after a daemon
  restart. (Since done: `shikisha_history` keeps it on disk.)
- **Compaction has no undo.** A tool result is kept as its first line, cut at
  `?SUMMARY_MAX` (`shikisha_proto:block/1`). The rest is gone, and nothing can
  expand it.
- **The log has no structure.** It is a flat list of styled lines. It has no
  turns or blocks, so nothing can fold one or jump between them.
- **The whole log is sent on every frame.** The console asks `{log, Id}` on
  every repaint, at most every 40 ms. That is fine at 2000 lines but not for a
  bigger log.

## What the best tools do

Sources are in the research digest below. Six patterns recur.

1. **They draw the transcript themselves on the alternate screen, and provide
   ways out to the terminal.** Codex, Claude Code (fullscreen), Toad, Crush,
   OpenCode and Amp all do this. Gemini tried the alternate screen and went
   back to inline, mostly over text selection.
   - Every one of them offers a way back to native tools. Claude Code's `[`
     writes the whole conversation, all tool output expanded, into native
     scrollback. `v` opens it in `$EDITOR`. Codex has a raw mode and prints the
     transcript on exit.
2. **Scrolling up stops following, and the way back is visible.** Claude Code
   shows "Jump to bottom · 3 new messages". Codex shows "return to latest",
   hidden once the last row is in view. Codex anchors the reading position to
   content, not to a screen row, so new output and rewrapping never move it.
   - Claude Code also pins the most recent prompt that scrolled out of view as
     a dim header row.
3. **Tool output is summarised by default, with two ways to see more.**
   - Expand one block: `space` on the block cursor in Toad and Crush, a click
     in Claude Code.
   - Show detail for everything: transcript mode (Claude Code `ctrl+o`, Codex
     `ctrl+t`) or a verbosity preset (OpenCode mini, Claude Code `/focus`).
4. **You can jump by structure.** Claude Code `{` and `}` go prompt to prompt,
   OpenCode `super+alt+[ ]`, Toad `alt+up/down` block to block. Zellij and
   WezTerm do the same in a plain shell through OSC 133 marks.
5. **Mouse capture costs native selection, and every tool offers a way out.**
   Shift-drag, a toggle for mouse mode, or turning mouse capture off. Claude
   Code's docs call it "the most common friction point".
6. **The detail view has pager keys.** `/`, `n`/`N`, `j`/`k`, `g`/`G`,
   `ctrl+u`/`ctrl+d`.

The multi-session views (Claude Code agent view, Codex Agent Command Center,
Toad `ctrl+s`, claude-squad) group sessions by state, with "needs input"
first. Claude Code's agent view still makes you attach fully to answer a
permission request. shikisha's footer and `v` request view already go
further than that.

## Recommendations for shikisha

**Stay full screen.** shikisha shows several sessions on one screen. Native
scrollback would interleave them, and inline mode cannot show the list.
Every tool comparable to shikisha owns its transcript, so shikisha should
too, and add the ways out.

### 1. Keep the reading position and follow the end (the main fix)

- Replace `scroll` (rows from the bottom) with two states:
  - `follow`: pinned to the end.
  - `{at, LineNo, RowOffset}`: anchored to a log line, counted from the
    oldest line.
  - New output then never moves what you read. A window resize only
    rewraps around the anchor.
- When not following, the rule above the log says `↓ 42 new lines · end`.
  `end` (or `G`) goes back to following.
- Keys:
  - `pgup`/`pgdn` move a page, minus two rows for context.
  - `ctrl+u`/`ctrl+d` move half a page.
  - `home`/`end` and `g`/`G` go to the ends.
- Sending a message goes back to following. Selecting another session keeps
  each session's own position, held in the console only.
- Keep the log by size, not by line count (for example a few MB a session),
  so that a long session keeps its morning.

This is a change to `shikisha_screen` with a small one in
`shikisha_session`. It needs no protocol change.

### 2. A way out to the terminal (`o`)

- Leave the alternate screen and print the whole log of the session into the
  terminal's own scrollback. Use the same cleaning and `paint/1` as a frame,
  with every block expanded. A key brings the console back.
- The terminal's own scrolling, search, selection, copy and tmux copy mode
  then all work on it. This answers "copy text out" without mouse capture or
  OSC 52.
- Rules this touches:
  - CLAUDE.md says session text reaches the terminal only through
    `frame/3` or `safe/1`. This needs a third sanctioned function, say
    `shikisha_screen:transcript/2`, with its own unsafe-text test, and the
    rule extended to name it.
  - Do not hand the log to `$PAGER` through a temp file. That writes
    conversation to disk, which the privacy section of the README rules out.

### 3. Blocks instead of lines: fold, expand and jump

- The log becomes a list of blocks: `prompt`, `text`, `tool` (the call with
  its result, the whole result kept up to a cap), `permission` and `note`.
  Each block carries its turn number. Lines are rendered from blocks at frame
  time.
- Tool blocks are one line by default, as today, but the result is kept, so
  `space` expands the block under the cursor and `t` toggles detail for all
  of them. The cursor is a bar in the gutter, moved with `[`/`]`.
  - `[`/`]` are taken by the search today. Search could use `n`/`N` instead,
    as a pager does.
- `{`/`}` jump to the previous or next prompt.
- A dim header row shows the prompt of the turn you are reading once it is
  out of view.
- ACP already reports tool calls as updates with a status and content
  (PR #9), so a block is the natural unit for both drivers.
- Rules this touches:
  - The session state changes shape, so it needs a `code_change` clause.
  - The `log` reply changes shape, so `shikisha_conn:version/0` is bumped.
  - The store is not touched: it never holds log lines.

### 4. Send only the new lines

- `{log, Id, Since}` returns the blocks after a sequence number. The console
  keeps a copy and asks for the full log only on select or reconnect.
- This becomes necessary once step 1 keeps more history.
- It also bumps the protocol version.

### 5. Smaller items, each optional

- `z`: zoom the log to the whole screen and hide the session list. Done:
  while zoomed, `up`/`down` scroll the log a row instead of selecting.
- Synchronized output: bracket each frame with `?2026h`/`?2026l` so that a
  repaint never shows half a frame. Terminals that do not support it ignore
  it.
- Mouse wheel. Two options:
  - Alternate-scroll mode `?1007h`. The terminal turns the wheel into
    up/down keys in the alternate screen, and native selection keeps working.
    It conflicts with up/down selecting a session. Not checked across
    terminals (Windows Terminal, macOS Terminal). shikisha sets no mouse
    mode: while zoomed the arrows scroll, so a terminal that already turns
    the wheel into arrows in the alternate screen scrolls the log with it.
    Setting `?1007h` was left out because a terminal that has it on by
    default would be left with it off after the console exits.
  - SGR mouse `?1000h`+`?1006h` behind a toggle, which costs native
    selection. Step 2 makes this less needed.
- The log after a daemon restart: done. shikisha keeps each session's log in
  a file of its own (`shikisha_history`) rather than reading the CLI's
  transcript, which is a private format and differs per agent.

### Order

1, then 2 (each a small PR, no protocol change), then 3 and 4 together (one
protocol bump), then whatever of 5 daily use asks for.

## Research digest (sources)

- Codex CLI:
  - https://github.com/openai/codex/pull/7601: tui2, the transcript is the
    source of truth.
  - https://github.com/openai/codex/pull/47178: full-screen transcript by
    default.
  - https://github.com/openai/codex/pull/20819: raw output mode, for clean
    native copy.
  - https://github.com/openai/codex/pull/62986: agent command center as a
    sidebar.
  - `codex-rs/tui/src/transcript_view.rs`: content anchors, return to latest.
- Claude Code:
  - https://code.claude.com/docs/en/fullscreen: follow, jump to bottom,
    sticky prompt, `[`, `v`, mouse friction.
  - https://code.claude.com/docs/en/interactive-mode: collapsing, `ctrl+o`,
    `/focus`.
  - https://code.claude.com/docs/en/agent-view: the multi-session view.
- Toad:
  - https://willmcgugan.github.io/announcing-toad: why not inline.
  - https://github.com/batrachianai/toad: block cursor, `alt+up/down`,
    `space` folds a block.
- OpenCode:
  - https://opencode.ai/docs/keybinds/: half page, jump between user
    messages, export to `$EDITOR`.
  - https://opencode.ai/docs/cli/: `mini` and its verbosity presets.
- Crush: https://github.com/charmbracelet/crush (`internal/ui/model/keys.go`):
  `space` folds, `ctrl+d` shows details, a follow flag.
- Gemini CLI:
  - https://github.com/google-gemini/gemini-cli/pull/13623: alternate buffer
    reverted.
  - https://geminicli.com/docs/reference/keyboard-shortcuts
- Warp blocks: https://docs.warp.dev/terminal/blocks/block-basics
- Zellij and OSC 133: https://zellij.dev/documentation/shell-integration.html
- Synchronized output (mode 2026):
  https://gist.github.com/christianparpart/d8a62cc1ab659194337d73e399004036
