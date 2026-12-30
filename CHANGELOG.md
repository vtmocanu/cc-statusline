# Changelog

All notable changes to cc-statusline are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [v3.14.0] - 2026-12-30

A new default theme, Mono, in dark, light and auto modes.

### Added
- `mono-dark`, `mono-light` and `mono-auto`: no painted backgrounds, a gray text hierarchy, one indigo accent on the session handle, and color only where it carries state (dirty markers, usage, alerts). Bars draw usage with `━` on a thinner `─` track, so the fill boundary is visible without relying on color. Primary text uses the terminal's own foreground color, so the session, topic and directory stay readable even when the OS appearance and the terminal background disagree; if your terminal does not follow the OS, choose `mono-dark` or `mono-light` explicitly.
- `lumen-dark` and `lumen-light`: tinted chips with a solid indigo handle and an unboxed second line.
- `halo-dark` and `halo-light`: solid capsules on a rose, peach, sand and mint ramp.

### Changed
- The default theme is now `mono-auto`, which follows the OS appearance like `tokyo-auto` does. `default`, unknown and empty choices resolve to it. If you never chose a theme, the statusline changes look on upgrade; run `cc-statusline-theme set tokyo-auto` to keep the previous one. A saved or explicit `tokyo-auto`, and the `classic` fallback for an existing color-overrides file, are unchanged.

## [v3.13.0] - 2026-12-26

The statusline works with GLM and other models run through claudish.

### Added
- GLM and other non-Claude models served through [claudish](https://github.com/MadAppGang/claudish) and LiteLLM: line 2 shows the plain model name (`glm-5.3-flash-max`, not `litellm@...`) and its context usage. Claude rate limits, account badge, dollar cost, prompt-cache timer and service status (and Codex limits, for a GPT model behind a provider prefix) are hidden, and their background fetches skipped, because they describe an account the session does not use.
- Line 2 leaves room for the provider, cost and context segment claudish appends to it, for any model run through claudish.

### Changed
- The staged, modified and untracked counts are read in parallel, so a slow `core.fsmonitor` daemon delays a render once instead of three times.

### Fixed
- The context export records `provider@model` ids in `model_id` instead of leaving it empty.

## [v3.12.0] - 2026-12-25

Rate-limit bars show where usage should be by now.

### Added
- Pace marker: a `┃` in the 5h and 7d bars shows how much of the window has passed, colored by the same projection as the arrows (coral = will overshoot, gold = on pace, plain = safe).
- `STATUSLINE_BAR_WIDTH` (default `10`, 5 to 20): the most cells a rate-limit bar may use. Bars grow from 5 cells only into room line 2 has left.

### Changed
- The marker replaces the `↑`/`→` pace arrows wherever bars are drawn, including for an explicit `STATUSLINE_PACE=1`. Phone and minimal layouts have no bars and keep the arrows. `STATUSLINE_PACE=arrow STATUSLINE_BAR_WIDTH=5` restores the previous look; `STATUSLINE_PACE=0` still hides pace entirely.

### Fixed
- The unused part of the context and rate-limit bars is fainter in `tokyo-day`, `tokyo-night` and `nord`. Those themes draw both parts with the same glyph, and in `tokyo-day` the two were almost equally bright, hiding where usage ends.
- Pace arrows no longer appear for a window whose reset has already passed.
- Zero-padded reset times or durations in the GPT rate cache are read as decimal instead of failing as octal.

## [v3.11.0] - 2026-12-18

The account badge names the ccswap account a session is logged in as.

### Added
- Automatic [ccswap](https://github.com/errhythm/ccswap) account badge: when ccswap's roster exists, line 2 names the slot the session's login matches (its alias, else a short email name such as `john.smi`). Local reads only, `CLAUDE_CONFIG_DIR` aware for `ccswap run` profiles, hidden for `CLAUDE_CODE_OAUTH_TOKEN` sessions and Codex models; a `profile-labels.json` label wins. Disable with `STATUSLINE_CCSWAP=0`.

### Fixed
- The profile badge reads the config Claude Code actually uses (`CLAUDE_CONFIG_DIR`, or a legacy `.config.json`) instead of always `~/.claude.json`, so a session on another config home is no longer labelled with the default login's profile.
- A `CLAUDE_CODE_OAUTH_TOKEN` session whose rate-limit scan is skipped (`STATUSLINE_RL_SHARE=0`, `CC_STATUSLINE_RL_CACHE`, or an empty `CC_STATUSLINE_RL_KEY`) is labelled by its token hash, as documented, instead of the config login's profile.

## [v3.10.0] - 2026-12-11

The context readout follows Claude Code's auto-compact window.

### Changed
- Line 2 shows context as `19% · 76k/1M` instead of `19% of 1000k`. Since Claude Code v2.1.336 the native percentage counts toward the auto-compact window when auto-compact is on (about 400k on most 1M models; the full window when it is off), while `context_window_size` still reports the full window, so the old label misread 19% of 400k as 19% of 1M. The percentage stays Claude Code's own (progress toward compaction); the pair is the measured input tokens over the full window. It is hidden before the first response, after `/compact`, and on held GPT values. The phone layout keeps `ctx NN%`.
- Context export: README now documents that native `used_pct` is compaction-relative on Claude Code v2.1.336 and later when auto-compact is on. The record format is unchanged.

## [v3.9.0] - 2026-10-31

Codex credit balance and GPT-6.1 usage estimates, with provider-aware profile badges and optional Claude 5h limits.

### Added
- GPT-6.1 Sol session credit-equivalent estimates at published model-specific rates, including fractional cached-input pricing and Fast/Ultrafast purchased-credit multipliers. Mixed GPT-5.6/6.1 sessions retain per-response pricing and response-ID deduplication.
- Official Codex available account credit balance (`N cr`) beside the existing GPT session credit-equivalent estimate when `STATUSLINE_GPT_LIMITS=1`. Reuses the read-only Codex snapshot and private cache, supports zero and credit-only snapshots, hides stale/malformed/unlimited balances independently of valid rate windows, and drops both credit readouts on phone layouts. High-precision balances are preserved in the cache and compacted for display (`54906.0662120000` becomes `54.91k cr`).

### Changed
- Hide Claude 5h limits when successful account usage JSON or response headers omit that window, preserving weekly-only rendering and genuine 0% windows. Fresh authoritative snapshots hide absent 5h windows; unkeyed sessions resume freshness comparison after TTL, while keyed sessions retain account-isolated fallback. Native weekly-only data cannot clobber an unexpired or newer two-window cache. Malformed/partial responses preserve the last valid cache.
- Hide Claude account/profile badges on Codex-detected sessions, including transcript-corrected GPT and when GPT limits are disabled. Claude session badges remain unchanged.

## [v3.8.0] - 2026-10-13

Opt-in context export: other local tools can read each session's context fill from a small private JSON file.

### Added
- Opt-in context export (`STATUSLINE_CTX_EXPORT=1`): each render atomically writes a private per-session JSON record (context fill, measured tokens, window size, whether the value is native, computed, held or a default, timestamp, model and Claude Code version) under `${XDG_STATE_HOME:-~/.local/state}/cc-statusline/ctx/`, for other local tools. Schema documented in the README. Records not rewritten for at least seven days are pruned by a best-effort sweep at most about once a day.

## [v3.7.0] - 2026-10-09

Themes are here. The default is now `tokyo-auto` (Tokyo Night, or Tokyo Day when the OS is in light mode). Pick a theme with `cc-statusline-theme`; run `cc-statusline-theme set classic` for the previous look. Users with `~/.claude/statusline-color-overrides.json` and no theme chosen keep `classic` automatically.

### Added
- Packaged `cc-statusline-theme` chooser with real renderer previews, an optional fzf picker, numbered-menu fallback, and `list`, `set`, `reset`, `preview`, and `current` commands. Choices are saved atomically under the XDG config directory and take effect on the next render; an explicit `STATUSLINE_THEME` overrides the file.
- Selectable themes via `STATUSLINE_THEME`: `classic`, `hue-dark`, `nord`, `phosphor`, `synthwave`, `tokyo-night`, `tokyo-day`, `tokyo-auto`, `gruvbox`, `dracula`, `catppuccin`, and the `default` alias. Classic preserves the original output byte for byte. Project color overrides apply only to `classic` and `hue-dark`; every theme retains adaptive wide/phone layouts and distinct status alerts.

### Changed
- Session descriptions remember the last auto title across a user rename, using a private per-session cache without transcript reads. Descriptions matching the visible handle are hidden case-insensitively; uncached renamed sessions show only the handle.
- Synthwave uses the bright neon pink/purple/cyan gradient, bold white text and light lilac separators. Fixed service glyphs keep their alert colors on a dark cell for contrast. Picker previews use the same resolved appearance as their Auto hint.
- The original palette is now `classic`. The new default, `tokyo-auto`, selects Tokyo Night or Tokyo Day from OS appearance with a private 60-second cache. `default` is an alias for `tokyo-auto`; existing color overrides retain Classic until a theme is chosen.
- The theme picker marks the effective current choice, including an explicit theme in `statusLine.command`, and starts there when fzf supports it. Saved choices report when active and idle sessions redraw, or when settings prevent the saved choice from applying. Preview and test Git repositories disable persistent filesystem monitors.
- Repo-wide session counts now follow the handle on line 1, or the directory and branch on phones. Counts drop whole when space is tight; only the upgrade notice remains right-aligned.

### Fixed
- `install.sh` could fail intermittently with a Git archive error under `pipefail` when tar closed the streaming pipe early. The archive is now written to a private temporary file and extracted in a separate step.

## [v3.6.0] - 2026-10-04

### Added
- Repo-wide session counts on line 1 (`STATUSLINE_PEERS`, on by default). When another Claude Code session works in the same repository (linked worktrees included), the right edge of line 1 counts every session, this one included, by state: `⚙` busy, `◷` background shells running, `?` idle and waiting on your answer (reverse video), `○` idle. Zero counts are omitted, the segment is hidden for a lone session, and the count the current session belongs to is bracketed (`[⚙N]`, `[◷N]` or `[○N]`); the current session never counts as `?`. States come from Claude Code's internal session registry; `?` is a hint from the end of each idle session's transcript. Codex peer threads are not counted. The segment shares line 1's spare columns with the update indicator and is dropped, never truncated, when it does not fit.

### Fixed
- GPT sessions no longer flash a false `0%` context reading. A GPT session was observed reporting a context window with all four `current_usage` counters and both totals at 0 (used 0%, remaining 100%) between two normal readings; for a GPT effective model that exact shape now shows the last valid percentage in dim gray (bar and number, wide and phone layouts) while the capacity stays current. The value comes from a private per-session snapshot (`ctx-last-<session_id>`, mode 600, atomic replace). A reading is stored only when the transcript has an assistant entry (completion fields are not checked) after its last compact boundary with the same input and cache counters and the same raw or effective model, so a pre-compaction frame read after the boundary is never stored; the entry records that boundary's uuid as its epoch, and a reading is re-proven whenever its percentage or counters change. A hold needs the same session id, raw and effective model, transcript path and window size, the same transcript file (same device and inode, not shorter, the 4 KB before the recorded size unchanged; earlier edits are not detected), and an unchanged epoch from a full read of the transcript in which boundary and provenance candidate lines are strictly parsed (a malformed boundary candidate, a boundary uuid that is not a uuid, or an unterminated last line declines). Null or missing usage, any other shape, a key change, an unproven new reading, a failed check, and a Claude render delete the snapshot; genuine decreases, including a real `0%` with input tokens, and Claude sessions render exactly as before. Test seam: `CC_STATUSLINE_CTX_CACHE`.

## [v3.5.1] - 2026-09-30

### Changed
- The prompt-cache cooldown timer is now on by default (`STATUSLINE_CACHE_TIMER` defaults to `1`; set it to `0` to hide it). It still hides itself on older Claude Code without `.prompt_cache`, when caching is off, and on GPT panes. The cache hit rate (`STATUSLINE_CACHE`) stays opt-in.

## [v3.5.0] - 2026-09-30

### Added
- Opt-in prompt-cache cooldown timer (`STATUSLINE_CACHE_TIMER=1`) on line 2, after the cache hit rate. While the main conversation's cache is warm it shows a fire icon and the minutes left, rounded up (`42m`, `<1m` in the final minute), colored by the share of the TTL remaining, with a fire-alert icon in the last 20% and a dim `·5m` tag for a 5-minute TTL. Once cold it shows a snowflake and the tokens the next message re-caches (`184k`, `1.2M`, or `cold` when unknown, e.g. after `/compact`). The data comes only from Claude Code's documented stdin `.prompt_cache` (v2.1.251+): no transcript scan. The timer is hidden when the object is absent, when caching is off, when `warm` is true but the TTL or expiry is invalid, and on OpenAI-backed panes (detected from the effective model, independent of `STATUSLINE_GPT_LIMITS`), because Claude Code stamps its own Anthropic TTL on those responses while OpenAI reports no expiry. When line 2 is short on room the timer is kept and the hit rate is dropped first.

## [v3.4.1] - 2026-09-23

### Fixed
- The effort level now shows the live session value. Claude Code reports it as stdin `.effort.level` (and exports `CLAUDE_EFFORT`), which the statusline now reads first; it used to read only a `/model` or `/effort` confirmation in the transcript and then `effortLevel` in `~/.claude/settings.json`, so a session whose live effort differed from the saved default (for example set at launch) showed the stale default instead. Only a short lowercase word is accepted from either source; anything else falls back to the old transcript and settings lookup, which stays for older Claude Code builds.

## [v3.4.0] - 2026-09-10

### Added
- Opt-in GPT/Codex plan limits with `STATUSLINE_GPT_LIMITS=1`. Detected GPT OAuth sessions read the official Codex CLI's `account/rateLimits/read` snapshot through the new background `codex-usage-fetch.sh`, so Codex retains ownership of ChatGPT credentials and token refresh and no inference request is spent. The separate private cache maps 5h and weekly windows by duration, supports either window independently, preserves each exact reported duration for pace arrows, and never falls back to Claude percentages when GPT data is missing or stale. The feature is off by default and excludes OpenAI API-key routes.
- Provider-aware line-2 service status for opt-in GPT sessions. The existing Statuspage-compatible fetcher selects exactly one `Codex API` component from OpenAI's components endpoint, fails closed on missing, duplicate, or malformed matches, and writes a separate Codex-status cache. GPT renders never show Claude status, and their icon links to `status.openai.com`.
- GPT-5.6 Sol ChatGPT credit-equivalent usage estimates through `gpt-credits-fetch.sh`. The helper streams the current main transcript plus subagents, deduplicates repeated response IDs, skips unrecognized models, and caches each session separately. It applies only the flat ChatGPT rates published on 2026-09-10 (100/M uncached input, 10/M cached input, 500/M output), with no API USD conversion or long-context multiplier. A nonzero cache-creation count makes the estimate unavailable because the ChatGPT table does not define that rate. Displays as `211.29 cr` or compact `2.07k cr`; disable with `STATUSLINE_GPT_CREDITS=0`.

### Changed
- GPT renders suppress Claude Code's native dollar-cost segment because it applies Claude list prices to GPT token counts and is not valid OpenAI billing. The scoped ChatGPT credit-equivalent estimate replaces that position when available; Claude dollar-cost behavior is unchanged.

## [v3.3.0] - 2026-09-02

### Added
- Update indicator for cc-statusline itself: when a newer release exists, line 1 ends with a gold `⇡ X.Y.Z` at its right edge, hyperlinked (OSC 8) to that release's GitHub page. Nothing is shown while you are current. A new background helper, `cc-statusline-update-fetch.sh` (shipped by `install.sh` and the Homebrew formula), polls GitHub's "latest release" endpoint at most once an hour per user (unauthenticated, no credential) and caches the tag, which the statusline compares numerically against its installed `VERSION`. The segment is placed in the padding line 1 already has under a wider line 2, so it normally costs no columns; when line 1 is the wider line and appending it would breach the width budget it is dropped for that render, never truncated. Both the fetcher and the statusline accept only a plain `v?MAJOR.MINOR.PATCH` tag, so a malformed or tampered response can never reach the terminal escape. On by default; disable with `STATUSLINE_UPDATE_CHECK=0` (`STATUSLINE_HYPERLINKS=0` keeps the text and drops the link).

## [v3.2.0] - 2026-08-27

### Added
- Context-window fill on the phone/slim layout: line 2 now shows `ctx NN%` before the 5h/7d rate limits, in the same label + colored-percentage grammar (green/gold/coral on the same thresholds). It reuses the context percentage the wide layout already renders as `NN% of NNNk`, so it costs no extra work. On by default; `STATUSLINE_CTX=0` restores the previous phone tiers verbatim. It rides the line-2 tier ladder as the first segment to shed: the widest tier keeps `ctx` plus both reset countdowns, the middle tier keeps `ctx` plus bare percentages, and the narrowest drops `ctx` so the rate limits (the phone line's reason to exist) always survive.

## [v3.1.0] - 2026-08-20

### Added
- Clickable service-status icons via OSC 8 terminal hyperlinks. The line-1 GitHub icon links to `githubstatus.com` and the line-2 Claude icon links to `status.claude.com`, so Cmd+click (macOS) or Ctrl+click (Linux/Windows) opens the relevant status page. On by default; disable with `STATUSLINE_HYPERLINKS=0`. Only fixed glyphs are wrapped (never truncation-ladder text), and `measure_cols` strips the OSC 8 escape so the link stays zero-width for layout. Requires a terminal that supports OSC 8 hyperlinks (Ghostty, iTerm2, Kitty, WezTerm); elsewhere the sequence is swallowed and the icon shows as plain text. `FORCE_HYPERLINK=1` (Claude Code env) can help when a supporting terminal renders the escape literally over SSH or tmux.

## [v3.0.0] - 2026-08-17

### Added
- Session name (`@handle`) as the first segment on line 1: the addressable name other Claude sessions use to message this one (`SendMessage({to: "<handle>"})`, e.g. `@uzi-60`). It is read from Claude Code's per-session registry (`~/.claude/sessions/*.json`, the `.name` field matched to the session by its id), which reflects both the auto-derived default handle and a `/rename`. On by default; hide with `STATUSLINE_SESSION_NAME=0`. That registry is an internal Claude Code file, so the read is best-effort: if its shape changes in a future release, the handle simply does not show.
- `STATUSLINE_TOPIC=0` to hide the descriptive session title on line 1.

### Changed
- The line-1 descriptive title now comes from Claude Code's native session name (the `.session_name` payload field: your `/rename` value, else the auto-generated session title), instead of a locally synthesized label. No hook, credential, transcript excerpt, or API quota is involved. It is absent until Claude Code has named the session, so a brand-new session may show no title briefly.

### Removed
- The optional `UserPromptSubmit` session-topic hook (`hooks/session-topic-capture.sh`), which called Claude Haiku to generate a `Project: Focus` label and wrote `~/.claude/session-topics/{session_id}.txt`. The native `.session_name` field replaces it. If you registered this hook in `settings.json`, remove that `UserPromptSubmit` entry: the script no longer ships (dropped from `install.sh` and the Homebrew formula), and the title is now native. **If you leave the entry in place after upgrading**, Claude Code prints `session-topic-capture.sh: No such file or directory` on every prompt (a non-blocking hook error, harmless but noisy). Deleting that one `UserPromptSubmit` entry stops it; the leftover `~/.claude/session-topics/` cache is dead and safe to delete.

## [v2.15.0] - 2026-08-17

### Added
- GitHub service-status icon on line 1, right after the branch. On by default; disable with `STATUSLINE_GITHUB_STATUS=0`. It uses the same glyph vocabulary and colors as the Claude service icon (green `✓` operational, gold `~` degraded, orange `⚠` incident, coral `✗` partial/major outage), and shows **only** when the current repo has a `github.com` remote, since GitHub's health is only worth a column where you actually push to it. On any other repo the separator and glyph are both absent, so line 1 looks exactly as before. GitHub publishes the same Atlassian Statuspage API as Claude, so the icon reuses `claude-status-fetch.sh` pointed at `githubstatus.com` (auto-refreshed every 60s in the background) with its own per-user cache.

### Changed
- `claude-status-fetch.sh` is now a generic Statuspage fetcher. It takes an optional `CC_STATUSLINE_SVC_URL` (defaulting to `status.claude.com`), and `CC_STATUSLINE_IGNORE_INCIDENTS` now honors an explicitly empty value as "ignore nothing" (via the `-` rather than `:-` default), which is what the GitHub path passes to turn off the Claude-only mythos/fable suspension filter. Claude's behavior is unchanged.

## [v2.14.2] - 2026-08-12

### Fixed
- The pace-arrow early-window suppression floor is now `max(duration/50, 900)` instead of a bare `duration/50`. The 2% ratio suited the 7-day window (~3.4h of settling) but gave the 5-hour window only 6 minutes, so a burst in the opening minutes still projected wildly (8% used in 8 min projected ~300%, a false "on pace"). The 15-minute absolute minimum gives short windows a real settling period; the 7-day window is unaffected. See issue #8.

### Documentation
- Recorded the pace-arrow's one load-bearing assumption in a comment: the projection treats the 5h/7d limits as fixed/anchored windows, confirmed by the single-reset-epoch unified rate-limit headers (`anthropic-ratelimit-unified-5h-reset` / `-7d-reset`), which only make sense for anchored windows.

## [v2.14.1] - 2026-08-04

### Fixed
- The phone layout's context fallback (`ctx NN%`, shown when an account has no rate limits yet) is now a sheddable line-2 segment instead of part of the base. Appended to the base nothing could drop it, so with the account badge enabled and no rate limits, every viewport from 20 to 23 columns rendered 23 columns and the padding pass widened line 1 to match, which is the overflow that makes `cli-truncate` drop line 2. Shipped in v2.14.0; it needs all three conditions at once (badge on, no rate limits, a viewport under 24 columns).

### Documentation
- `STATUSLINE_PHONE_COLS` is documented as a floor rather than the whole rule. Since v2.14.0 the tier is also re-decided after measuring line 2's wide base, so a long model name or a large cost readout can select the phone layout well above 60 columns (measured: 74 with a cost readout, 94 with a long display name). The README and the env-var table said 60 was the threshold.
- The v2.14.0 entry below did not mention two of its own behaviors: the measured wide-to-phone fallback, and the codepoint-aware truncation that fixed multibyte names under `LC_ALL=C`. Both are described there now.
- Corrected a stale line claiming the script "estimates" visible columns; it has measured them since v2.14.0, and the priority list omitted two components.

## [v2.14.0] - 2026-08-04

### Added
- Phone layout for narrow viewports. Claude Code exports `COLUMNS`/`LINES` to the statusline process (v2.1.153+) and they carry the viewport of the client doing the viewing, so a session opened in the Claude mobile app renders at `COLUMNS=52` while the same session at the desk renders at `COLUMNS=324`, each with its own layout. Below `STATUSLINE_PHONE_COLS` (60) line 1 keeps the folder, branch and dirty markers, and line 2 keeps the account badge plus both rate-limit windows with their pace arrows and reset countdowns (`↻`); topic, model, effort, elapsed, cost, context and cache are dropped. Force a tier with `STATUSLINE_LAYOUT=phone|wide`, or with a one-line `$XDG_CONFIG_HOME/cc-statusline/layout` file for clients that report no viewport.
- Phone-layout truncation ladder: the folder collapses to its leaf before anything is character-truncated, the branch keeps its tail (worktree branches share long prefixes), then dirty markers drop, then the branch and folder are trimmed.

### Changed
- `STATUSLINE_WIDTH` is now a hard cap rather than a fixed width: a reported viewport narrower than it wins, a wider one never raises it. Terminals that report nothing behave exactly as before.

### Fixed
- Phone truncation no longer deletes a short branch name. Bash returns the empty string for a negative offset larger than the string, so the trim step collapsed any branch of 7 characters or fewer to a bare `..` (`main`, `develop`) and widened an 8-character one to `..release1`. A branch at or below the floor is now left intact, and dropped wholesale only as a last resort.
- A long account label no longer displaces the rate limits in the phone layout. The badge sits in line 2's base, which no tier can shed, so a 28-character label survived while the windows it pushed out were the reason that line exists. It is capped at 8 columns with an ellipsis, so a truncated label reads as truncated rather than silently naming a different account.
- The phone truncation ladder now converges. It could previously bottom out with line 1 still over budget, so a narrower viewport rendered a wider line (a 30-column viewport produced 51 columns), which is exactly the overflow that makes Claude Code's `cli-truncate` drop line 2.
- The layout tier is re-decided after measurement, not from the width alone. Line 2's wide base (model, effort, clock, cost, context) has no truncation step, so a viewport just above `STATUSLINE_PHONE_COLS` could drop every rate tier and still overflow: a 61-column viewport rendered 74 columns. If the wide base plus the service icon does not fit, the render falls back to the phone layout. An explicit `STATUSLINE_LAYOUT` is never overridden.
- Truncation is codepoint-aware. Bash counts bytes for `${#s}` and `${s: -n}` outside a UTF-8 locale, while width is measured in codepoints, so under `LC_ALL=C` a multibyte directory or branch name shed about a third of what the ladder intended and could be cut mid-character, emitting invalid UTF-8. ASCII still takes the pure-bash path.

### Security
- Validate every value that reaches bash arithmetic, from the environment (`STATUSLINE_WIDTH`, `STATUSLINE_GLYPH_MARGIN`, `CC_STATUSLINE_NOW`, plus the new `COLUMNS` and `STATUSLINE_PHONE_COLS`) and from the stdin JSON (`context_window.context_window_size`, `cost.total_duration_ms`). The JSON path needs control of what Claude Code sends rather than just the process environment, so it is a narrower threat model, but the sink is identical. Bash evaluates a variable's value as an arithmetic expression and performs command substitution inside array subscripts while doing so, so an unvalidated value in `$(( ))` was arbitrary command execution: `STATUSLINE_WIDTH='PCT[$(touch /tmp/PWN)]'` ran the command on every render, exit 0, normal-looking output, empty stderr. Present since the initial public release; it needs an attacker who can already set the statusline process's environment (a hostile repo's direnv, another process on the box). A non-numeric value now falls back to the default instead of aborting the render under `set -u`, which previously blanked the statusline entirely (`STATUSLINE_WIDTH=abc`).
- Silence three stderr paths that broke the empty-stderr contract without affecting output: a `COLUMNS` value too large for the shell's integer conversion, a non-numeric `STATUSLINE_RL_AUTH_TTL` or `STATUSLINE_RL_BACKOFF` reaching a numeric `[`, and a layout-override file holding invalid UTF-8 (BSD `tr` only, under a UTF-8 locale).

## [v2.13.0] - 2026-07-18

### Added
- Native per-session cost on line 2, next to the clock (`⏱ 5m · $0.42`), read straight from Claude Code's stdin `cost.total_cost_usd` (no ccusage, no transcript parsing, no network). Shown in USD with 2 decimals (a real-but-tiny cost shows `$<0.01` rather than a misleading `$0.00`); fresh sessions with no cost yet show nothing. Hide it with `STATUSLINE_COST=0`.

### Changed
- The prompt-cache hit-rate segment (`⚡ NN%`) on line 2 is now off by default; enable it with `STATUSLINE_CACHE=1` (previously shown by default, hidden with `STATUSLINE_CACHE=0`).

## [v2.12.1] - 2026-07-15

### Fixed
- Token sessions (`CLAUDE_CODE_OAUTH_TOKEN`) no longer show the default keychain account's rate-limit bars. The stdin `rate_limits` come from Claude Code's account-agnostic shared `~/.claude.json` `.cachedUsageUtilization` cache, so on a multi-account machine they can carry a different account's numbers. Previously, once a fetched (authoritative) line aged past its TTL, the display fell back to comparing the per-account cache against stdin; because two accounts have different reset windows, that compare could pick the wrong account and even overwrite the token's own cache with the keychain numbers. An account-specific session (any session whose cache is keyed, i.e. `RL_KEY` set) now trusts ONLY its own per-account fetched line, shown even when stale, and never compares against or seeds from stdin. With no fetched line yet it shows no rate bars rather than the wrong account's; a bare 4-field line left by the old behavior is ignored and self-heals on the next successful fetch.

### Changed
- `STATUSLINE_RL_BACKOFF` default lowered from 900s to 300s, so a transient double failure (usage endpoint plus the Messages header-probe fallback) does not blank an account's bars for a quarter hour. The probe is cheap and already gated to one attempt per minute per account.

## [v2.12.0] - 2026-07-14

### Added
- Header-probe fallback for accounts the usage endpoint refuses. `/api/oauth/usage` returns 429 to a `CLAUDE_CODE_OAUTH_TOKEN` credential that the Messages API accepts (HTTP 200), which left token sessions with no way to learn their own limits. The same numbers ride on every Messages API response as `anthropic-ratelimit-unified-*` headers, so on a non-200 from the usage endpoint the fetcher now issues a minimal request (haiku, `max_tokens: 1`) and reads 5h/7d utilization (a 0-1 fraction, verified against the usage endpoint: `0.55` == 55%) and reset epochs off the headers. The probe only runs after the usage endpoint fails and costs a token or two of the account's quota; `STATUSLINE_RL_PROBE=0` disables it (the account then backs off and keeps Claude Code's numbers).

## [v2.11.2] - 2026-07-14

### Fixed
- The usage fetcher now backs off on HTTP errors instead of retrying every minute: a non-200 response (observed: the usage endpoint returns 429 to a `CLAUDE_CODE_OAUTH_TOKEN` credential while accepting the same account's requests on the Messages API) drops a `.backoff` marker, and the statusline stops spawning fetches for that account while it is fresh (`STATUSLINE_RL_BACKOFF`, default 900s). A later success clears the marker. Transport failures (no HTTP status) stay on the plain 60s gate.

## [v2.11.1] - 2026-07-14

### Fixed
- Usage-fetch attempts are now gated to one per minute per account (persistent `.fetching` marker, success or failure alike). Previously a FAILED fetch wrote no stamp, so every render retried within the 30s marker window; against an already rate-limited `/api/oauth/usage` (observed HTTP 429) the retry pressure never let the limit clear.

## [v2.11.0] - 2026-07-14

### Added
- Per-account authoritative usage fetcher (`claude-usage-fetch.sh`): the statusline now asks `/api/oauth/usage` directly with the SESSION'S OWN credential (the scanned `CLAUDE_CODE_OAUTH_TOKEN` for token sessions, the stored login otherwise) in the background, writing a stamped 5-field line into the per-account rate-limits cache. While the stamp is fresh (default 300s, `STATUSLINE_RL_AUTH_TTL`) the fetched snapshot is displayed unconditionally instead of the stdin `rate_limits`, which Claude Code serves from the account-agnostic shared `~/.claude.json` `.cachedUsageUtilization` cache (whichever account fetched last), so on multi-account machines every session's bars showed one account's numbers. Fetches are throttled (60s staleness + a 30s `.fetching` marker across sessions); `STATUSLINE_RL_FETCH=0` disables the fetcher.

### Security
- The fetcher receives the token via stdin (never argv or env) and sends the Authorization header through `curl --config -` on stdin, so the credential is never visible in the process list; it is only ever sent to `api.anthropic.com` over HTTPS with a `cc-statusline/x.y.z` User-Agent, and only its short cksum hash appears in cache filenames. Fetched payloads are validated field-by-field (typed, clamped, epoch-capped) and any failure leaves the cache untouched.

## [v2.10.0] - 2026-07-14

### Added
- Profile badge now labels token-launched sessions: when the rate-limits account scan detects a `CLAUDE_CODE_OAUTH_TOKEN` session, the badge is looked up in `~/.claude/profile-labels.json` by the token's cksum hash (same key as the per-account rate-limits cache) instead of the keychain account UUID from `~/.claude.json`, which token sessions never update. Unlabeled accounts show a `NNNNNN?` hint. Badge documented in the README (it previously wasn't).

## [v2.9.1] - 2026-07-14

### Fixed
- Shared rate-limits cache is now keyed per account: sessions launched with `CLAUDE_CODE_OAUTH_TOKEN=... claude` use their own cache file (`rate-limits-<cksum-of-token>`, the token itself is never stored), so a token session's bars no longer pollute the default keychain account's sessions (and vice versa). Token-less sessions keep the unsuffixed path. Claude Code consumes the token variable before spawning subprocesses and the statusline stdin JSON carries no account identifier, so the key is recovered from the exec-time environment of the ancestor `claude` process (`/proc/PID/environ` on Linux, `ps eww` on macOS/BSD, max 6 hops, owner-readable only). `CC_STATUSLINE_RL_KEY` overrides the detected key (manual account label / test seam; empty forces the shared unsuffixed cache). Covered by two new harness tests (cross-account isolation, ancestor env scan).

## [v2.9.0] - 2026-07-13

### Added
- Shared per-user rate-limits cache: every render compares its stdin `rate_limits` snapshot against a cached account-wide one (by resets_at/used% freshness, never file mtime) and displays whichever is fresher, writing the fresher snapshot back. Idle sessions on `statusLine.refreshInterval` now show fresh 5h/7d bars instead of values frozen at their last API call. `CC_STATUSLINE_RL_CACHE` overrides the cache path (test isolation); `STATUSLINE_RL_SHARE=0` disables the feature entirely.

### Security
- Rate-limits cache writes are atomic (tmp file + `mv`, mode 600, reaped on interrupted write) and every field, cached or from stdin, is length-capped, digit-validated, and re-clamped to its valid range before use, so a tampered or malformed cache line can never feed bad values into rendering.

## [v2.8.0] - 2026-07-10

### Added
- Homebrew tap distribution (issue #4): `brew install vtmocanu/tap/cc-statusline`, alongside `install.sh`. The formula (template in `Formula.rb.tmpl`) installs the three scripts plus `VERSION` into `libexec` and puts a `cc-statusline` wrapper on PATH; a bare symlink would break the script's sibling-fetcher and `VERSION` lookups. Declares `coreutils` (GNU `timeout`, not stock on macOS), `jq`, and `uses_from_macos` curl/perl. `caveats` prints the `settings.json` snippets.
- Dev-mode toggle in the brew wrapper: write a working-tree path to `~/.config/cc-statusline/dev-dir` (or set `CC_STATUSLINE_DEV_DIR`) and `cc-statusline` runs that copy instead of the brewed one; remove the file to switch back. Takes effect on the next render, no `settings.json` edit.
- `.github/workflows/release.yml`: on each `v*` tag (or `workflow_dispatch` for an existing tag), renders the formula and pushes it to `vtmocanu/homebrew-tap` via the reusable `homebrew-tap.yml` from `github.com/vtmocanu/task`. Requires the `HOMEBREW_TAP_TOKEN` repo secret. GitHub Releases stay manual (CHANGELOG-derived notes).

### Security
- Release pipeline hardening from the pre-release audit: the brew Taskfile include is pinned to a commit SHA in CI (the publish step holds a cross-repo PAT, so it must not track `task@main`), release.yml validates the tag against strict semver before it reaches Task templating, and the reusable publish task is now `silent:` so the tap-token-bearing clone URL is never echoed into public CI logs.

### Fixed
- `install.sh` dependency check now includes `timeout` (GNU coreutils), a real runtime dependency of `statusline.sh` on macOS that was never verified; README dependency table updated to match.

## [v2.7.1] - 2026-07-10

### Added
- Documented `statusLine.refreshInterval` (Claude Code setting, seconds): re-runs the statusline on a timer so idle sessions keep fresh rate-limit reset times, service health, and usage bars. Recommended snippet (installer output and README) now includes `"refreshInterval": 60`; remove the line to update only on activity. No script change: Claude Code fires the timer, the script is unchanged.

### Fixed
- Release hygiene: v2.7.0 was tagged without a CHANGELOG section, VERSION bump, or GitHub Release (installs of that tag report User-Agent `cc-statusline/2.6.0`). The section below is backfilled and VERSION is now 2.7.1.

## [v2.7.0] - 2026-07-10

### Added
- Teammate-model hint: when the session has in-process agent-team teammates served by a different model, the model segment gains a compact family hint (`Fable 5 +opus`), so a focused teammate view is not misread as running on the session model. Claude Code sends no focused-agent info in the statusline payload (verified on v2.1.206), so this is derived from recent subagent transcripts: newest 12 `agent-*.jsonl` active in the last 5 minutes, last 100KB of each, cached 60s per session, with strict charset gates on ids and cache content.

## [v2.6.0] - 2026-07-05

### Fixed
- Agent-pane statuslines showed the parent session's model because Claude Code's stdin JSON misreports `.model` for agent sessions; the model name is now derived from the most recent `"type":"assistant"` transcript entry (validated, prettified) when it differs from stdin. Main-session output is unchanged except for the one turn right after a `/model` switch, where the last assistant entry still carries the previous model until the next response and then self-heals.

## [v2.5.1] - 2026-06-30

### Changed
- CI: bump `actions/checkout` to v7 and `arduino/setup-task` to v3 (the latter clears the Node 20 deprecation warning on the CI runner). No change to the shipped statusline.

## [v2.5.0] - 2026-06-30

### Added
- Service-status incident filter: incidents (and components) whose name matches `CC_STATUSLINE_IGNORE_INCIDENTS` (case-insensitive regex, default `suspend.*(mythos|fable)`) are ignored, so a long-lived model-suspension notice no longer keeps the status icon lit. The default keys on the suspension sentence, not the bare model name, so a real future incident for those models (e.g. "Elevated error rates on Fable 5") is still reported.
- Fetcher test harness `tests/run-fetch-tests.sh` (13 cases, run in both locales via `task test-fetch` and CI): suspension filter, real-incident survival, severity ranking, fail-closed parsing, and injection safety.
- `CC_STATUSLINE_SVC_DATA` test seam: the fetcher reads a JSON fixture instead of hitting the network (same spirit as `CC_STATUSLINE_SVC_CACHE` / `CC_STATUSLINE_SVC_FETCH` / `CC_STATUSLINE_NOW`).

### Changed
- Service-status severity is now derived from the worst non-ignored, non-operational component, independent of the page-level indicator (`none/minor/major/critical`), which a persistent ignored incident keeps pinned.

### Fixed
- Degraded/partial/major service-status icons (`~` / `✗`) never rendered: the fetcher wrote the page-level indicator (`minor:...`), but the statusline only matches component-severity prefixes (`degraded_performance:` / `partial_outage:` / `major_outage:`). The fetcher now emits those prefixes.
- A non-empty non-JSON response (proxy or Cloudflare error page) or an invalid `CC_STATUSLINE_IGNORE_INCIDENTS` regex wrote a false `operational` (green check): `eval "$(jq ...)"` guarded eval's exit status, not jq's. The fetcher now leaves the existing cache untouched on any parse failure, matching the network-error path.

### Security
- Command injection (RCE) in the status fetcher: a JSON array in `.status.description` from the status endpoint reached `eval` through `@sh` (which emits multiple shell tokens for an array, not one quoted string) and executed arbitrary commands with the user's privileges, re-triggered roughly every 60s. Every field interpolated into the eval'd `@sh` output is now coerced with `tostring`; the name fields additionally sit behind jq `test()`, which fails the run closed on a non-string. Exploitation requires control of the TLS-validated `status.claude.com` response body.

## [v2.4.0] - 2026-06-21

### Added
- New env var `STATUSLINE_GLYPH_MARGIN` (default `3`): reserves columns for Nerd Font glyphs that render double-width in some terminals. Set to `0` on a known mono-width font to reclaim those columns.
- `VERSION` file at the repo root: single source of truth for the script version. The topic hook and status fetcher now send `User-Agent: cc-statusline/<version>` on every request (was a hardcoded stale `cc-statusline/2.0.1` in the hook and an off-convention `claude-code-statusline/1.0` in the fetcher).

### Changed
- **Width measurement rebuilt**: the bash character-count estimate (`L1_EST`/`L2_BASE_W`) is replaced by `measure_cols`-driven truncation run before truncation decisions. All truncation paths (K8s context, branch, topic, DIR, rate-detail tier) now use one ANSI-aware codepoint measurement, eliminating the documented off-by-2 between the estimate and post-truncation recalculations.
- **Rate-detail tier selection**: the compact/minimal fallback tier is now chosen from a real measurement of each candidate (full/compact/minimal) with the service icon reserved, not from a fixed character reserve. Fixes line 2 overflow at 116 visible columns (width 110) caused by 3-digit percentages, long reset countdowns, or a trailing service-status icon.
- **DIR truncation (new)**: a long single cwd path segment on line 1 is now truncatable (trimmed keeping the tail/leaf). Previously there was no DIR truncation, causing overflow at ~132 cols.
- Test harness `WIDTH_SLOP` now defaults to `0`: the script and harness measure identically, so no tolerance slop is needed.
- Runtime files (lock, counter, service-status cache) moved from predictable world-writable `/tmp` paths to a per-user mode-700 runtime directory (`XDG_RUNTIME_DIR` / `TMPDIR`, uid-scoped `/tmp` fallback).

### Fixed
- Line 2 could exceed the safe width and be dropped by Claude Code's `cli-truncate`: the rate-detail tier was chosen from a fixed reserve that ignored 3-digit percentages, long reset countdowns, and the trailing service-status icon. Now bounded. Reproduced at 116 cols (width 110).
- A long single cwd path segment overflowed line 1: no DIR truncation existed. Reproduced at 132 cols. DIR is now truncatable.
- Width off-by-2 between the initial bash estimate and post-truncation recalculations: all truncation now uses `measure_cols` (one ANSI-aware codepoint pass).
- Topic silently vanished on Linux: used `gsed` with no fallback on line 160. Now uses `perl` (already a hard dependency).
- `install.sh` dependency check incorrectly required `gsed` on macOS and was Linux-blind. Removed (perl covers the use case).
- Displayed percentages are clamped to 0-100: a malformed field could previously print `105%` or `-30%`.
- DIR mishandled a trailing slash in cwd.

### Security
- Session topic and profile label are sanitized of ANSI/OSC/control bytes before printing: a crafted or model-generated topic could otherwise spoof the terminal tab title or clear the screen. The hook also strips control bytes when writing the topic file.
- `session_id` is validated to a safe charset before use in any file path (path-traversal guard), in both the statusline and the hook.
- Runtime files moved out of predictable world-writable `/tmp` paths into a per-user mode-700 directory (see Changed above).

## [v2.3.1] - 2026-06-21

### Fixed
- **Profile badge `enabled: false` toggle never worked.** The gate read the flag with `jq -r '.enabled // true'`, but jq's `//` alternative operator treats `false` (not just `null`) as "absent", so `false // true` evaluates to `true` and the badge stayed on. Setting `"enabled": false` in `~/.claude/profile-labels.json` had no effect; the only way to hide the badge was `STATUSLINE_PROFILE=0` or deleting the file. Replaced with `jq -r '.enabled != false'`, which yields `false` only when the flag is explicitly `false` and `true` for both `true` and absent (default-on preserved).

## [v2.3.0] - 2026-06-19

### Added
- **Cache hit rate (line 2)**: a compact `⚡ NN%` readout tucked right after the context size (`of 1000k ⚡ 92%`), showing what fraction of the last API call's input tokens was served from the prompt cache (`cache_read_input_tokens / (input_tokens + cache_creation_input_tokens + cache_read_input_tokens)`, from `context_window.current_usage`). The percentage color is inverted relative to the context bar: green when most of the context is cached (good), coral when caching is cold. The segment is omitted when `current_usage` is `null` (before the first API call and after `/compact`) or when no input tokens are present. It is the lowest-priority line-2 element: the rate-limit detail claims width first (its tier is chosen from the base width excluding cache, so the reset countdowns are never squeezed out), and cache renders only in the measured leftover. Raise `STATUSLINE_WIDTH` to fit both comfortably. Opt out with `STATUSLINE_CACHE=0`. Fixture `06-cache.json` covers it.
- **Rate-limit pace arrows (line 2)**: each rate limit can show an arrow after its percentage projecting where usage is headed by the window reset (`projected% = used% × window_duration / elapsed`, integer math, no `bc`): `↑` coral when you'll exhaust the cap before reset (projected > 115%), `→` gold when roughly on pace (85-115%). Under-consuming (the common case) shows **no** arrow, so the glyph reads as an alert and reclaims its width. Suppressed during the first 2% of a window and whenever `resets_at` is missing/zero. Opt out with `STATUSLINE_PACE=0`. Fixture `07-pace.json` covers both directions deterministically via the new `CC_STATUSLINE_NOW` clock override; the harness also pins that clock and disables the profile badge so width is identical across machines and locales.
- `Taskfile.yml` with the validation suite (`task shell:syntax`, `task shell:lint`, `task test`, `task test-c-locale`, `task ci`). The `shell:` tasks are included from the reusable [`shell.yml` in vtmocanu/task](https://github.com/vtmocanu/task) (local checkout when developing, public raw URL in CI). CI installs [go-task](https://taskfile.dev) via `arduino/setup-task` and runs these tasks instead of inline shell, so local validation and CI are the same commands.

### Changed
- **Project moved from Codeberg to GitHub**: the repo now lives at [github.com/vtmocanu/cc-statusline](https://github.com/vtmocanu/cc-statusline). The Codeberg repo is archived and kept as a pointer. CI moved from Forgejo Actions (`.forgejo/workflows/ci.yml`) to GitHub Actions (`.github/workflows/ci.yml`), which now also runs the test harness under `LC_ALL=C` to guard the v2.1.3 locale regression.

## [v2.2.1] - 2026-05-13

### Changed
- **Profile badge: read account UUID from `~/.claude.json` instead of calling the OAuth API.** Claude Code itself maintains `.oauthAccount.accountUuid` (plus `.emailAddress` and `.organizationName`) in `~/.claude.json` on every login. Tools like [claude-account-switcher](https://github.com/Symbioose/claude-account-switcher) swap this field atomically when you switch accounts. By reading from this file directly, the statusline:
  - **Drops the network call** to `api.anthropic.com/api/oauth/profile` — instant render, no latency, works offline.
  - **Drops the Keychain dependency** — no more `security` CLI requirement, so the feature now works on **Linux as well as macOS**.
  - **Drops the access-token cache** — the local jq read is fast enough to do on every render.
- `~/.claude/label-current-profile.sh` helper now reads from `~/.claude.json` too (same single source of truth); no API call needed.

## [v2.2.0] - 2026-05-13

### Added
- **Opt-in account profile badge** (line 2): for users who switch between multiple Claude Code logins (work/personal), the statusline can now show a colored chip after the effort level identifying the active account. Reads the access token from the macOS Keychain, calls `https://api.anthropic.com/api/oauth/profile`, and looks up the returned `account.uuid` in `~/.claude/profile-labels.json` for a user-defined label + color. Result is cached in `/tmp/claude-profile-label` keyed by the access token, so the network call only fires on token rotation (every few hours) or when you switch accounts. Disabled by default — feature is off unless the JSON file exists with `enabled: true`. Also disabled when `STATUSLINE_PROFILE=0`. macOS-only (uses the `security` CLI); silently no-ops on other platforms. Named colors: `red`, `orange`, `yellow`, `green`, `blue`, `purple`, `cyan`, `gray`. Unknown UUIDs render as a `XXXXXX?` hint in gray so users know to add a mapping.

## [v2.1.3]

### Fixed
- **Test harness locale dependency**: `tests/run-tests.sh` `vis_cols` was using `LC_ALL=en_US.UTF-8 wc -m` to count visible columns. On CI containers (notably `ghcr.io/catthehacker/ubuntu:act-latest`) the `en_US.UTF-8` locale isn't generated, glibc silently falls back to `C`, and `wc -m` then counts **bytes** instead of characters. Each multi-byte char on line 2 (`▰▱│·` plus the powerline corners and Nerd Font icons) inflated the count by 2-3, pushing measured width from ~111 to ~143 cols and failing fixtures 01/04/05. Replaced with a perl one-liner using `Encode::decode("UTF-8", ...)` and `length()`, matching the script's own `measure_cols` helper. Locale-independent.

## [v2.1.2]

### Fixed
- **Linux portability**: `statusline.sh` and `hooks/session-topic-capture.sh` no longer call BSD-only `stat -f %m`. Replaced with `date -r FILE +%s`, which works on both BSD/macOS and GNU/Linux. The previous form crashed on Linux with `line 350: File: unbound variable` because GNU stat's `-f` is filesystem-stat mode, whose default output contains a `File:` line that bash arithmetic then tried to evaluate as a variable name.
- **`tail -r` portability**: replaced with a `_reverse_file` helper that tries `tac` (GNU) first, then `tail -r` (BSD), then `cat` as a last resort. This affected the effort-level detection in `statusline.sh`.
- **`format_reset` runaway output**: rate-limit reset times more than 99 days in the future now display as `99d+` instead of `95191d2h`. A garbage `resets_at` value can no longer blow out line 2.

### Added
- **`CC_STATUSLINE_SVC_CACHE` and `CC_STATUSLINE_SVC_FETCH` env vars**: override the service-status cache file path and the fetcher script path. Used by the test harness for isolation; defaults preserve existing behaviour.

### Tests
- The harness now sets the new env vars to scratch-dir paths so tests don't pollute `/tmp/claude-service-status` or spawn the real `curl`-driven fetcher in the background.
- Fixtures use `resets_at: 0` so the time display is deterministic regardless of when CI runs.

## [v2.1.1]

### Fixed
- `.forgejo/workflows/ci.yml` no longer uses `runs-on: docker`, which is not a valid label on Codeberg's hosted Forgejo Actions runners. The workflow now targets `codeberg-small` and consolidates the previous three jobs (shellcheck, bash-syntax, tests) into one job using the default `ghcr.io/catthehacker/ubuntu:act-latest` image, with apt-installed dependencies. See [codeberg.org/actions/meta](https://codeberg.org/actions/meta) for the runner labels.

## [v2.1.0]

### Added
- Forgejo Actions CI workflow (`.forgejo/workflows/ci.yml`) running `shellcheck`, `bash -n`, and the test harness on every push and pull request.
- `tests/` directory with a runnable test harness (`tests/run-tests.sh`) and 5 mock JSON fixtures covering happy path, empty input, missing rate limits, near-full context, and a long project name.
- `KNOWN_ISSUES.md` documenting the bash-based width estimation off-by-a-few-cols bug and its `WIDTH_SLOP` workaround.
- `images/screenshot.png` and a screenshot in the README.
- Per-OS dependency install commands and a troubleshooting section in the README.

### Changed
- `install.sh` now uses `git archive` to extract the chosen ref into a temp directory, instead of `git checkout`. The user's working tree is no longer mutated when running `--version vX.Y.Z`.
- `install.sh` reports upgrade/reinstall transitions when re-run (`upgraded vA.B.C -> vX.Y.Z`).
- `install.sh` checks for `curl` and (on macOS) `gsed` in addition to `bash`/`jq`/`perl`.

## [v2.0.1]

### Fixed
- `hooks/session-topic-capture.sh` no longer sends `User-Agent: claude-code/2.1.4`. The hook now identifies itself as `cc-statusline/2.0.1`. The user's OAuth token (with the `oauth-2025-04-20` beta header) is what authorises the request; the previous UA value impersonated the official client and shouldn't have shipped publicly.
- `statusline.sh` now wraps the tab-title `printf` to `/dev/tty` in a brace block so the bash redirection-setup error (`/dev/tty: Device not configured` in non-tty contexts like CI or piped tests) is caught by `2>/dev/null` instead of leaking to stderr.

## [v2.0.0]

Initial public release. Imported from a private mackup repo where the script lived as `statusline-modern.sh` and was previously versioned by file copies (`statusline-modern-vX.Y.Z.sh`). The 2.x version line is continuous with that internal history; there is no public v0/v1.

### Features
- Two-line ANSI statusline with project-aware background color (12-color hashed palette + manual override).
- Git info (branch, staged/modified/untracked counts).
- Kubernetes context with timeout to avoid exec-auth hangs.
- Session metrics: model name, effort level (low/medium/high/max), elapsed time.
- Context window bar and percentage.
- 5h and 7d rate-limit bars with reset countdowns, progressively compacted to fit available width.
- Claude service health indicator, refreshed every 60s from `status.claude.com` via `claude-status-fetch.sh`.
- Optional `UserPromptSubmit` hook (`hooks/session-topic-capture.sh`) that calls Claude Haiku to generate a `Project: Focus` label per session.
- Terminal tab title set from the topic or directory.
- Width-aware truncation of K8s context, branch, and topic to keep line 1 under the soft limit before Claude Code's `cli-truncate` drops line 2.

[Unreleased]: https://github.com/vtmocanu/cc-statusline/compare/v3.14.0...HEAD
[v3.14.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.13.0...v3.14.0
[v3.13.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.12.0...v3.13.0
[v3.12.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.11.0...v3.12.0
[v3.11.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.10.0...v3.11.0
[v3.10.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.9.0...v3.10.0
[v3.9.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.8.0...v3.9.0
[v3.8.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.7.0...v3.8.0
[v3.7.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.6.0...v3.7.0
[v3.6.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.5.1...v3.6.0
[v3.5.1]: https://github.com/vtmocanu/cc-statusline/compare/v3.5.0...v3.5.1
[v3.5.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.4.1...v3.5.0
[v3.4.1]: https://github.com/vtmocanu/cc-statusline/compare/v3.4.0...v3.4.1
[v3.4.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.3.0...v3.4.0
[v3.3.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.2.0...v3.3.0
[v3.2.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.1.0...v3.2.0
[v3.1.0]: https://github.com/vtmocanu/cc-statusline/compare/v3.0.0...v3.1.0
[v3.0.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.15.0...v3.0.0
[v2.15.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.14.2...v2.15.0
[v2.14.2]: https://github.com/vtmocanu/cc-statusline/compare/v2.14.1...v2.14.2
[v2.14.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.14.0...v2.14.1
[v2.14.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.13.0...v2.14.0
[v2.13.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.12.1...v2.13.0
[v2.12.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.12.0...v2.12.1
[v2.12.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.11.2...v2.12.0
[v2.11.2]: https://github.com/vtmocanu/cc-statusline/compare/v2.11.1...v2.11.2
[v2.11.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.11.0...v2.11.1
[v2.11.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.10.0...v2.11.0
[v2.10.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.9.1...v2.10.0
[v2.9.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.9.0...v2.9.1
[v2.9.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.8.0...v2.9.0
[v2.8.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.7.1...v2.8.0
[v2.7.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.7.0...v2.7.1
[v2.7.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.6.0...v2.7.0
[v2.6.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.5.1...v2.6.0
[v2.5.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.5.0...v2.5.1
[v2.5.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.4.0...v2.5.0
[v2.4.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.3.1...v2.4.0
[v2.3.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.3.0...v2.3.1
[v2.3.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.2.1...v2.3.0
[v2.2.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.2.0...v2.2.1
[v2.2.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.1.6...v2.2.0
[v2.1.3]: https://github.com/vtmocanu/cc-statusline/compare/v2.1.2...v2.1.3
[v2.1.2]: https://github.com/vtmocanu/cc-statusline/compare/v2.1.1...v2.1.2
[v2.1.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.1.0...v2.1.1
[v2.1.0]: https://github.com/vtmocanu/cc-statusline/compare/v2.0.1...v2.1.0
[v2.0.1]: https://github.com/vtmocanu/cc-statusline/compare/v2.0.0...v2.0.1
[v2.0.0]: https://github.com/vtmocanu/cc-statusline/releases/tag/v2.0.0
