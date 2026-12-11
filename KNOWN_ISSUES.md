# Known issues

## Width: codepoints vs. terminal cells (wide glyphs)

The width off-by-2 that used to live here is **resolved**. `statusline.sh` no longer
estimates line width in bash (`L1_EST` / `L2_BASE_W` are gone). Both lines, every
line-2 candidate (rate-detail tiers, cache, service icon), and the post-truncation
result are measured with a single ANSI-aware `measure_cols` (perl) helper, the same
codepoint count the test harness uses. Truncation targets `SAFE_WIDTH` exactly, so
the harness now runs with `WIDTH_SLOP=0`.

Residual caveat: `measure_cols` counts Unicode **codepoints**, but a terminal may
render a Nerd Font glyph (folder, git, k8s, model, clock, cache icons) as **two
cells**. That is genuinely terminal- and font-dependent and not knowable from the
script. To stay safe on terminals that render those glyphs double-width, truncation
targets `SAFE_WIDTH - WIDE_GLYPH_MARGIN` (default 3). Power users on a known
mono-width Nerd Font can reclaim those columns with `STATUSLINE_GLYPH_MARGIN=0`.

A perfect fix would need a wcwidth-style table that knows each glyph's cell count
per terminal; that is not worth the fragility, so the small documented margin
stands in for it.

**Workaround for tighter terminals**: set `STATUSLINE_WIDTH` a few columns below
your terminal's safe width (e.g. `STATUSLINE_WIDTH=105` for a 110-col container).

### The margin does not scale down to phone widths

The 3-column cushion above was sized for a 110-column line, where it is a
rounding error. In the phone tier it is the same 3 columns against a 40-column
line, and East Asian text makes that insufficient: `measure_cols` counts
codepoints, but a CJK character occupies two terminal cells. Measured with an
East-Asian-Width-aware counter, a Japanese directory name at a 32-column
viewport is 29 codepoints and **49 cells**, so the render believes it fits while
the terminal wraps or the container truncates it.

Truncation is correct in codepoints (including under `LC_ALL=C`, where bash's
own `${#s}` counts bytes; see `_clen`/`_head_cp`/`_tail_cp`), so this is
specifically a codepoints-vs-cells gap, not a locale bug. A real fix needs an
EAW-aware `measure_cols`, which would also let `WIDE_GLYPH_MARGIN` drop to 0 for
everyone. Until then, a mostly-CJK project name on a narrow client can still
cost you line 2.

## Viewport detection: `COLUMNS` works, `tput cols` still does not

Claude Code captures the script's stdout, so `tput cols` (and any language-level
terminal-size call) reads the pipe default, not the container. That has not
changed. What did change: since Claude Code v2.1.153 the statusline process is
given `COLUMNS`/`LINES`, and they carry the viewport of the client rendering the
session, not the machine running it. Verified on v2.1.220: the same session shows
`COLUMNS=52 LINES=38` for a render triggered from the Claude mobile app and
`COLUMNS=324 LINES=97` for one triggered at the desk, seconds apart.

Two consequences the script relies on:

- `SAFE_WIDTH` is narrowed to `COLUMNS - 1` when that is smaller than
  `STATUSLINE_WIDTH`; the configured width is only ever a cap, never raised.
- The layout tier is chosen per render, so a session can be wide on the desktop
  and phone-shaped on a phone at the same time.

Residual gap: a client that reports no viewport (or a stale one after a resize
with no session activity) renders at the last known width until the next tick.
`STATUSLINE_LAYOUT` or the `$XDG_CONFIG_HOME/cc-statusline/layout` file overrides
detection in that case.

## `perl` is a hard dependency

UTF-8-aware width measurement uses `perl` (a single helper, `measure_cols`).
This replaced the earlier macOS-only `gsed` dependency, so `gsed`/`gnu-sed` is no
longer required on any platform. `perl` ships by default on macOS and every Linux
distro and the GitHub Actions runner image, so this is a safe baseline; the
installer checks for it. (KNOWN_ISSUES previously floated migrating to `python3`;
we kept `perl` deliberately, since it was already the hard dependency and is ~2x
faster to start than `python3` for these tiny one-shot invocations.)

## Account detection for the rate-limits cache scans ancestor process envs

The shared rate-limits cache is keyed per account so `CLAUDE_CODE_OAUTH_TOKEN=...
claude` sessions don't cross-pollute the default keychain account's bars. Claude
Code consumes that variable before spawning subprocesses and the statusline stdin
JSON carries no account identifier, so the only available signal is the exec-time
environment of the ancestor `claude` process: `/proc/PID/environ` on Linux,
`ps eww` on macOS/BSD (both owner-readable only). Caveats:

- If a launcher breaks the ancestor chain (more than 6 hops between the
  statusline and `claude`, or a daemonized intermediary reparented to PID 1) or
  the platform hides process args, token sessions silently fall back to the
  shared unsuffixed cache: the pre-keying behavior, not a crash.
- The token itself never reaches disk or the cache filename; only a 32-bit
  `cksum` hash does. Different tokens for the *same* account get separate caches
  (less sharing than possible, never wrong values).
- `CC_STATUSLINE_RL_KEY=<label>` overrides detection entirely for setups the
  scan can't see through; empty forces the shared cache.

## Claude 5h windows are optional

A successful account response may omit 5h while retaining weekly limits. The
statusline hides absent 5h windows while an authoritative weekly-only snapshot
is fresh. After TTL, unkeyed sessions resume data freshness comparison; keyed
sessions retain only their own fetched cache. Native weekly-only data cannot
replace a two-window cache until its 5h expires and weekly data is no older.
Zero usage is not absence. Partial/malformed windows and responses without weekly
data preserve the last valid cache. This does not assume universal 5h removal.

## GPT limits follow the official Codex CLI login

`STATUSLINE_GPT_LIMITS=1` reads `account/rateLimits/read` from the locally
installed official Codex CLI. This keeps OAuth credentials out of cc-statusline
and makes the usage source independent of the model-routing integration, but it
also means the displayed account is the one from `codex login status`. A router
logged into a different ChatGPT account cannot be correlated from Claude Code's
statusline payload; leave the feature off in that setup.

The backend may expose only one recognized duration. For example, the default
`codex` bucket can carry a weekly window with no 5h window. The statusline shows
the available window and does not invent or infer a missing one. Additional
named metered buckets are not selected; this integration intentionally reads the
default `codex` bucket. Opaque model aliases such as `sol` are not detected
because the alias alone contains no provider or authentication information.
GPT pace arrows use each Codex window's exact reported duration rather than a
hardcoded 5h/7d value. Codex describes a rolling duration and reset timestamp, and
an active weekly reset stayed fixed while live usage increased, but a reset-to-zero
boundary has not been measured directly. The projection therefore assumes that an
active window resets at that fixed boundary. Zero-percent uninitialized/sliding
snapshots remain suppressed by `pace_arrow`.

The GPT service icon follows the exact `Codex API` component name from OpenAI's
components endpoint, not the overall page status. If OpenAI renames or duplicates
that component, the fetch fails closed and preserves the last valid separate
Codex cache instead of showing another component or Claude's status.

Claude Code's native `cost.total_cost_usd` applies Claude model prices to GPT
token counts, so GPT renders suppress it. The replacement `cr` value is a
ChatGPT credit-equivalent usage estimate, not billed dollars and not proof that
credits were deducted while plan usage remained included. It is scoped to the
published GPT-5.6 Sol rates (100/10/500 credits per million input/cached/output
tokens) and GPT-6.1 Sol rates (50/2.5/250). GPT-6.1 Fast/Ultrafast use 2x/6x
purchased-credit multipliers, not included-subscription usage multipliers.
Missing speed means Standard; unknown speeds fail closed. Unknown models are
skipped. Codex has no separate cache-write charge, but a nonzero proxy
`cache_creation_input_tokens` remains unsupported because its relationship to
reported input is unverified, making the whole estimate unavailable.
No API long-context multiplier or USD conversion is applied. The separate `N cr` value is the official available account credit balance from the same Codex login snapshot, not session usage or proof of deductions. Missing, malformed, unlimited, and stale balances are hidden, including values outside the supported nonnegative decimal format (up to 18 integer and 18 fractional digits). Zero is displayed explicitly. The estimate toggle does not hide the balance; disabling GPT limits does.

GPT context hold: a GPT session (`gpt-6.1-sol`, 872k window) was captured
sending 21%, then a context window whose four `current_usage` counters and both
totals were 0 (used 0%, remaining 100%), then 21% again. The native source of
that payload is not identified. The statusline holds the last valid value in
dim gray for exactly that shape and only for GPT effective models, without the
live token pair (a held frame has no counters). Limits:

- A value is stored only when the transcript has an assistant entry (its
  completion fields, such as `stop_reason`, are not checked) after its last
  compact boundary with the same input, cache-creation and cache-read
  counters and the same (raw or effective) model. This assumes Claude Code
  records the GPT response usage in the transcript with the counters it
  reports on stdin; if a route records them differently, nothing is ever
  stored and the native `0%` shows as before. A frame the transcript has not
  caught up with yet is not stored, and the older value is dropped.
- The hold needs the same compact epoch (uuid of the last `compact_boundary`),
  found by reading the whole transcript, JSON-parsing only boundary and
  provenance candidate lines (about 45-70 ms on a synthetic 40 MB file; it runs
  only on all-zero frames and when the percentage or counters change). A
  boundary line that does not parse, a boundary without a well-formed uuid,
  or an unterminated last line declines the hold.
- A `/rewind` (or other branch change) that leaves no null or new valid
  reading and no new compact boundary before an all-zero frame cannot be told
  apart from the transient case; the transcript identity checks (same device
  and inode, not shorter, the 4 KB before the recorded size unchanged) catch
  replacement, truncation and edits in that tail only, not appended branch
  switches or edits earlier in the same file (the transcript is assumed to be
  append-only).
- The hold has no time limit: as long as the payload stays all-zero and the
  transcript evidence still matches, the dim value stays.
- One small `ctx-last-<session_id>` file per GPT session remains in the
  per-user runtime directory after the session ends.

Setting the terminal tab title via `printf '\033]1;%s\007' > /dev/tty` only works
when the script has a controlling terminal. Under tmux, screen, and most CI
runners it silently no-ops (since v2.0.1, without leaking stderr). The title text
is sanitized of control bytes first, so a crafted session title cannot inject a
spoofed terminal title.

## OSC 8 hyperlinks on the status icons are terminal-dependent

The service-status icons are wrapped in OSC 8 hyperlinks (GitHub plus the
active Claude/OpenAI provider) so they are clickable;
`STATUSLINE_HYPERLINKS=0` turns this off. Caveats:

- **It is Cmd+click (macOS) / Ctrl+click, not a plain single click.** The
  terminal handles the click, not Claude Code; there is no statusline API for a
  single-click action, and none for triggering an in-app change (e.g. altering
  effort) from a click.
- **Terminal support varies.** Ghostty, iTerm2, Kitty, and WezTerm render OSC 8;
  Terminal.app and many others do not. Unsupported terminals generally swallow
  the escape and show the glyph as plain text, but a few may show it literally,
  in which case `FORCE_HYPERLINK=1` (a Claude Code env var) can help. tmux and
  screen strip OSC sequences unless passthrough is configured.
- **`/tui` fullscreen makes no difference.** Statusline hyperlinks behave the
  same in normal and fullscreen mode; fullscreen's mouse support applies to
  menus and lists, not the statusline.
- **Only fixed glyphs are ever wrapped.** The truncation ladder must never slice
  a hyperlinked segment (that would cut mid-escape), so links stay on the status
  glyphs, which are never truncated. `measure_cols` (and the test harness's
  `vis_cols`/`_strip_ansi`) strip the OSC 8 wrapper, so it is zero-width for
  layout, matching what a terminal actually renders.

## Repo-wide session counts read an internal registry

The line-1 session counts (`STATUSLINE_PEERS`) depend on Claude Code
internals and on redraw timing:

- **The registry is undocumented.** `~/.claude/sessions/<pid>.json` and its
  `.status` values (`busy`, `shell`, `idle`) are internal to Claude Code and
  may change in any release. The read is guarded: an unknown status is ignored
  and a missing registry hides the segment. The meaning of `shell` (turn ended,
  background shells still running) is inferred from observation, not
  documented.
- **`?` is a guess.** It reads the end of an idle session's transcript and
  flags a pending question prompt or a final line ending in `?`. A rhetorical
  question shows as `?`; a request phrased without a question mark shows as
  `○`.
- **A waiting session sees itself as `○`.** The current session is never
  counted as `?` (you are already looking at it), so its own statusline and
  the others' show the same total but a different split for as long as it
  waits on you: with idle sessions A and B where only A asked something, A
  shows `[○2]` and B shows `?1 [○1]`. This is intentional.
- **Counts can disagree briefly.** Each statusline counts when it redraws, so
  two sessions can differ by one for up to the `refreshInterval` while a
  session changes state. Without `refreshInterval`, an idle session never
  redraws and its counts go stale.
- **Paths are compared literally.** A session counts when its registry `.cwd`
  sits inside one of the repo's `git worktree list` paths. A cwd reached
  through a symlink, or a separate repository nested inside a worktree, can be
  miscounted.
