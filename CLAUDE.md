# CLAUDE.md

This file gives Claude Code (and any other agentic coding tool) the context it needs to work productively on **cc-statusline** without re-discovering the gotchas the maintainer has already hit.

The repo lives on GitHub: **github.com/vtmocanu/cc-statusline**. Use the `gh` CLI for all hosting operations (releases, CI runs, repo settings). It previously lived on Codeberg (codeberg.org/vtmocanu/cc-statusline, now archived as a pointer); historical CHANGELOG entries up to v2.2.1 reference Codeberg CI and Forgejo specifics.

## What this repo is

A two-line ANSI statusline for [Claude Code](https://claude.com/claude-code). It's a small bash-based tool, but the codebase has accumulated real lessons about portable shell, ANSI rendering, terminal width estimation, and Claude Code's undocumented statusline renderer behaviors. **Read `KNOWN_ISSUES.md` and the comments in `statusline.sh` before changing any width-related logic.**

The primary maintainer's machine runs the brew-installed copy day-to-day (`statusLine.command` is `STATUSLINE_WIDTH=130 STATUSLINE_GPT_LIMITS=1 cc-statusline`). For development, the brew wrapper's dev override points at the working tree. **The dev-dir file lives under `$XDG_CONFIG_HOME`, not a hardcoded `~/.config`**. The wrapper resolves it as `"${XDG_CONFIG_HOME:-$HOME/.config}/cc-statusline/dev-dir"`. Always check where `XDG_CONFIG_HOME` actually points before writing it (on the maintainer's machine it is remapped to `~/stuff/gitrepos/wxs/mackup/.config`, so writing to a literal `~/.config/cc-statusline/dev-dir` is a silent no-op because the wrapper never reads it):

```bash
D="${XDG_CONFIG_HOME:-$HOME/.config}/cc-statusline"
mkdir -p "$D"
echo ~/stuff/gitrepos/gh/vtmocanu/cc-statusline > "$D/dev-dir"   # next render uses the working tree
rm "$D/dev-dir"                                                   # return to the brewed copy
```

Edits are picked up on the next render (no restart). **Remove dev-dir when a dev session ends**, otherwise the statusline silently tracks unreleased code (and, when `XDG_CONFIG_HOME` points into a synced repo like mackup, leaves a stray untracked file there). Public users go through `brew install vtmocanu/tap/cc-statusline` (formula auto-published on tag push, see release.yml) or `install.sh`, which extracts a tag via `git archive` into `~/.local/share/cc-statusline/`. The brew wrapper honors a dev override (the `$XDG_CONFIG_HOME/cc-statusline/dev-dir` file, or the `CC_STATUSLINE_DEV_DIR` env var which takes precedence) pointing at a working tree.

Live blog post with design notes: https://hai.wxs.ro/ai-stuff/claude-statusline/

## Repo layout

```
cc-statusline/
├── cc-statusline-theme              Packaged chooser, real renderer previews and atomic XDG theme selection
├── statusline.sh                     Main script (called by Claude Code, reads JSON from stdin, outputs 2 lines of ANSI)
├── claude-status-fetch.sh            Background helper for Statuspage-compatible JSON. Defaults to Claude's summary; also reads GitHub's summary and, for opt-in GPT sessions, the exact OpenAI `Codex API` component into separate caches
├── claude-usage-fetch.sh             Background helper, fetches /api/oauth/usage with the session's own credential, writes the per-account rate-limits cache (authoritative 5-field line)
├── codex-usage-fetch.sh              Opt-in background helper, reads ChatGPT plan limits through the official Codex app server and writes the separate GPT rate-limits cache (optional windows and available credit balance)
├── gpt-credits-fetch.sh              Opt-in transcript-streaming GPT-5.6/6.1 Sol ChatGPT credit-equivalent estimator; scans main + subagents, deduplicates response IDs, writes a private session-keyed cache
├── cc-statusline-update-fetch.sh     Background helper, polls the GitHub "latest release" endpoint at most hourly, writes the per-user update-check cache (one line: the tag). Drives the line-1 right-aligned "⇡ X.Y.Z" update indicator (STATUSLINE_UPDATE_CHECK, on by default, shown only when the tag is newer than VERSION)
├── install.sh                        Installer for public users (--version vX.Y.Z, --uninstall, --help)
├── Formula.rb.tmpl                   Homebrew formula template (@@URL@@/@@SHA256@@ placeholders); rendered and pushed to vtmocanu/homebrew-tap by release.yml on each v* tag
├── examples/
│   └── statusline-color-overrides.json  Template for ~/.claude/statusline-color-overrides.json
├── tests/
│   ├── run-tests.sh                  Test harness (perl-based ANSI-aware width measurement)
│   ├── run-install-tests.sh          Deterministic archive/SIGPIPE regression, run by test-fetch in both locales
│   └── fixtures/*.json               Mock JSON inputs for normal, edge-case, width, model, and session-name renders
├── Taskfile.yml                      Validation tasks (shell:* from vtmocanu/task, test, test-c-locale, test-fetch, ci); used locally and by CI
├── .github/workflows/ci.yml          GitHub Actions CI: runs the Taskfile tasks on push/PR
├── .github/workflows/release.yml     On v* tags: renders the formula and pushes it to the tap (HOMEBREW_TAP_TOKEN secret); does NOT create the GitHub Release, that stays manual
├── images/screenshot.png             Hero image used by README
├── README.md                         Public-facing docs
├── CHANGELOG.md                      Keep-a-Changelog format, one section per tag
├── KNOWN_ISSUES.md                   Wide-glyph width margin, account-source caveats, dependencies, and terminal-specific behavior
├── LICENSE                           MIT
└── CLAUDE.md                         This file
```

## Development workflow

### Edit
The script lives where it runs. Edit `statusline.sh` directly; the maintainer's live statusline reflects changes on the next render.

### Validate
**Always run all five checks before committing.** They live in `Taskfile.yml` (requires [go-task](https://taskfile.dev)); CI runs the exact same tasks:

```bash
task ci              # all five checks in order
task test-themes-full # exhaustive theme matrix + step-1 phone sweep, both locales

# or individually:
task shell:syntax    # 1. bash -n on all scripts
task shell:lint      # 2. shellcheck -x -S warning (matches CI)
task test            # 3. test harness (tests/run-tests.sh)
task test-c-locale   # 4. test harness under LC_ALL=C (catches wc-m / bash-string-length issues)
task test-fetch      # 5. fetcher and installer tests, in both locales
```

The `shell:` tasks come from the reusable `shell.yml` in [github.com/vtmocanu/task](https://github.com/vtmocanu/task): the local checkout at `~/stuff/gitrepos/gh/vtmocanu/task` when developing, the public raw URL in CI (with `TASK_X_REMOTE_TASKFILES=1` and `task --yes`).

The fourth check is **mandatory** for any change that touches width calculation or string measurement. We've burned a CI cycle on this exact bug already (see `CHANGELOG.md` v2.1.3).

### Test ad-hoc with mock JSON
```bash
echo '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},"cwd":"'$PWD'","context_window":{"remaining_percentage":75,"context_window_size":1000000},"cost":{"total_duration_ms":300000},"session_id":"test","rate_limits":{"five_hour":{"used_percentage":15,"resets_at":0},"seven_day":{"used_percentage":2,"resets_at":0}}}' \
  | bash statusline.sh
```

Expected: exactly 2 lines on stdout, exit 0, empty stderr.

## Versioning and releases

Semver: `vMAJOR.MINOR.PATCH`. The 2.x line is continuous with the script's pre-public history (it lived as `statusline-modern.sh` in a private mackup repo and was internally tagged through v2.0.0); there is no public v0/v1.

### Release process (recipe)

```bash
cd ~/stuff/gitrepos/gh/vtmocanu/cc-statusline

# 1. Make code changes, test (see Validate section above)

# 2. Update CHANGELOG.md and bump the VERSION file
#    Move [Unreleased] entries into a new ## [vX.Y.Z] section (### Added / Changed / Fixed / Security)
#    Update the link references at the bottom (compare URL + new tag entry)
#    Set VERSION to X.Y.Z (no leading "v"): it single-sources the User-Agent in
#    the hook + fetcher, so it must be bumped every release or the UA goes stale.

# 3. Commit
git add -A
git commit -m "fix: short imperative summary

Longer body explaining the why, the root cause if it's a fix,
and any non-obvious decisions. Reference CHANGELOG sections by
version tag if helpful."
# Do NOT add Co-Authored-By trailers; the maintainer prefers clean attribution.

# 4. Tag (annotated, never lightweight)
git tag -a vX.Y.Z -m "vX.Y.Z - short title matching the CHANGELOG"

# 5. Push
git push origin main --tags
#    The tag push also fires .github/workflows/release.yml, which renders
#    Formula/cc-statusline.rb and pushes it to vtmocanu/homebrew-tap (needs the
#    HOMEBREW_TAP_TOKEN repo secret; re-run via workflow_dispatch with the tag
#    if it was missing). Verify it too when watching CI.

# 6. Wait for CI to go green before creating the release entry.
gh run watch "$(gh run list --workflow=ci.yml --branch=main --limit 1 --json databaseId --jq '.[0].databaseId')" --exit-status

# 7. Create the GitHub Release entry from the CHANGELOG section
awk -v tag="vX.Y.Z" '
  /^## \[/ { if (in_section) exit; if ($0 ~ "## \\[" tag "\\]") { in_section = 1; next } }
  /^\[.*\]: / { if (in_section) exit }
  in_section { print }
' CHANGELOG.md > /tmp/release-notes.md

gh release create vX.Y.Z --title "vX.Y.Z: short title" --notes-file /tmp/release-notes.md

rm -f /tmp/release-notes.md
```

### Patch release for a single fix
For an urgent patch (CI broken, security issue): follow the same recipe but bump only PATCH. We've shipped six releases in fast succession (v2.0.0 → v2.1.3) using exactly this process.

## Optional Claude 5h window

Claude caches retain the four-field native / five-field authoritative format, with an empty first pair for absent 5h (`||SEVEN_PCT|SEVEN_RESET|FETCHED_EPOCH`). Successful usage JSON and header probes accept weekly-only responses; weekly data stays required, and malformed/partial windows preserve the prior cache. Native weekly-only snapshots replace two-window snapshots only after the cached 5h reset expires and their weekly reset/usage tuple is no older. Authoritative omission applies while the fetch stamp is fresh; unkeyed sessions resume normal native/cache freshness comparison after TTL. Account-keyed sessions still use only their own stamped fetched cache, even stale, never native cross-account data. Preserve real 0% windows and measured wide/phone rendering.

## Official Codex credit balance

The private GPT rate cache accepts the original seven fields plus an optional eighth available-credit balance. `codex-usage-fetch.sh` reads `.credits` from the same selected default Codex snapshot, with no extra request or credential access. Only finite nonnegative decimal strings (18 integer digits, 18 fractional digits maximum) with boolean `hasCredits` and `unlimited == false` are accepted, including zero even when `hasCredits == false`. Unlimited/malformed credits do not discard valid windows. Credit-only snapshots are accepted. `statusline.sh` independently validates the optional field and applies `STATUSLINE_GPT_AUTH_TTL`; it compacts the balance to two decimals (`54906.0662120000` becomes `54.91k cr`, zero is `0 cr`) beside the unchanged session estimate, with both measured in `COST_SEG` and dropped on phones. Balance follows `STATUSLINE_GPT_LIMITS`; `STATUSLINE_GPT_CREDITS` still controls only the estimate. Tests use the existing GPT cache seam, never another real cache. Hide the Claude profile badge on Codex-detected effective models, including transcript corrections and when GPT limits are off; preserve it for Claude models.

## Proxied models (claudish / LiteLLM)

`EXT_MODEL=1` marks a model served by neither the Claude nor the ChatGPT account: `glm-*`, or a claudish `provider@model` id unless the effective model is Claude. The prefix is stripped before the transcript comparison, except on Claude ids (`claude-x@20251001` is a Vertex version); `PROXIED_MODEL` remembers it, so a prefixed GPT id never enters the Codex-limits path. The export's `model_id` keeps the stdin id. Every Claude- or Codex-account segment and fetcher must check `EXT_MODEL`, including new ones.

claudish 15.4.7 wraps the user's statusline command and appends its own segment to the last line, with no opt-out. `CLAUDISH_W` reserves an upper bound of that width on line 2 only, from `CLAUDISH_TOKEN_FILE`; the harness unsets that variable. Do not print the cost here too: claudish already does. Do not name `CLAUDISH_ACTIVE_MODEL_NAME` or `CLAUDISH_IS_LOCAL` in the `statusLine.command`: claudish then drops the user's statusline.

## Testing

### What the harness checks
For each fixture in `tests/fixtures/`:
- Exit code 0
- Exactly 2 stdout lines
- Each visible column count within `SAFE_WIDTH + WIDTH_SLOP` (default 110 + 0)
- Empty stderr

### Why `WIDTH_SLOP=0`
Width measurement was rebuilt around a single ANSI-aware `measure_cols` (perl) pass: the script truncates against the exact same codepoint count the harness measures, so it never exceeds `SAFE_WIDTH` and the slop is gone. The script still keeps a small real-terminal cushion via `WIDE_GLYPH_MARGIN` (truncating to `SAFE_WIDTH - 3`), but that is invisible to the harness (it only makes lines shorter). See `KNOWN_ISSUES.md`. `WIDTH_SLOP` stays overridable for debugging.

### Why tests override every cache and fetcher
The statusline normally writes its caches under a per-user mode-700 runtime dir (`$XDG_RUNTIME_DIR`/`$TMPDIR`, uid-scoped) and spawns background helpers when they are stale. In tests this would:
- Pollute the maintainer's real caches and fight with the live statusline
- Cause cross-fixture contamination
- Launch network reads or the logged-in Codex app server

The harness points every cache and helper seam at its scratch directory: `CC_STATUSLINE_SVC_*`, `CC_STATUSLINE_CODEX_SVC_*`, `CC_STATUSLINE_RL_*`, `CC_STATUSLINE_GPT_*`, `CC_STATUSLINE_UPDATE_*`, `CC_STATUSLINE_CTX_CACHE` (the GPT context-hold snapshot), and `CC_STATUSLINE_CTX_EXPORT_DIR` (the opt-in context export; the harness also unsets `STATUSLINE_CTX_EXPORT`). Codex usage tests use `CC_STATUSLINE_CODEX_DATA` for response parsing and a fake `CC_STATUSLINE_CODEX_BIN` for the JSONL handshake, so they never touch the real Codex login. Credit tests build isolated main/subagent transcript trees under the harness scratch directory. Keep that isolation whenever a new fetcher or fixture is added.

### Adding a new fixture
1. Create `tests/fixtures/0N-name.json` with a JSON shape that exercises the case you care about
2. Use `"resets_at": 0` for rate limits (deterministic; non-zero values produce time-dependent output that breaks under `LC_ALL=C` and caps tests to a window)
3. Run `bash tests/run-tests.sh` and `LC_ALL=C bash tests/run-tests.sh`
4. If the fixture fails, fix the script (or the fixture if the failure is expected) before committing

## CI

`.github/workflows/ci.yml` runs on every push and PR. One job, five steps, each calling the matching Taskfile task (`shell:syntax`, `shell:lint`, `test`, `test-c-locale`, `test-fetch`); the `LC_ALL=C` run guards the v2.1.3 locale regression. `task` itself is installed via `arduino/setup-task` (SHA-pinned), and the `shell:` tasks are fetched from the public raw URL of github.com/vtmocanu/task (`TASK_X_REMOTE_TASKFILES=1` + `task --yes`).

House CI baseline (keep these when editing the workflow):
- Top-level `permissions: contents: read` (least privilege)
- `persist-credentials: false` on checkout (test-only workflow, never pushes)
- Every action SHA-pinned with a trailing `# vX.Y.Z` comment; Renovate bumps the SHA + comment
- `timeout-minutes` on the job, `concurrency` group with `cancel-in-progress: true` keyed on `github.ref`
- Triggers: `push` to main + tags, `pull_request` (never `pull_request_target`)

`ubuntu-latest` ships `shellcheck`, `jq`, `perl`, and `bash` preinstalled; no apt-get step needed.

## Portability gotchas

The script started life on macOS and accumulated portability fixes for Linux CI. The pattern: **for any system command, check both BSD and GNU**.

Helpers in `statusline.sh` (defined near the top, after the initial guards):
- `_file_mtime "$file"`: uses `date -r FILE +%s`, portable across BSD and GNU. Don't use `stat -f %m` (BSD-only) or `stat -c %Y` (GNU-only).
- `_reverse_file "$file"`: tries `tac` (GNU), then `tail -r` (BSD), then `cat` as last resort.

Other portable patterns we use:
- `perl` for ANSI-stripping and character counting (not `wc -m`, which falls back to byte-counting in `C` locale)
- `printf '%b'` (not `echo -e`) for escape handling
- Explicit `2>/dev/null` and `|| true` on every external command, since `set -uo pipefail` (no `-e`) means external failures shouldn't crash the script

## Width measurement (rebuilt)

Line widths are measured with a single ANSI-aware `measure_cols` (perl) helper, run **before** truncation decisions, not estimated in bash. One batched call measures line 1, line 2's base, every rate-detail tier candidate, the cache hit-rate and cache-timer segments, and the service icon; truncation (priority K8s > peers > branch > agent > mode > topic > dir) re-measures only when a line actually overflows. Line 2 picks the widest rate-detail tier that fits, reserving the service icon's real width. This replaced the old bash `L1_EST`/`L2_BASE_W` estimate and its off-by-2. Common-case cost is ~2 perl invocations per render.

Two paths cost more, both bounded and both off the common path. A viewport that cannot fit line 2's wide base re-runs the whole batch once after switching to the phone layout (one extra call). And the truncation ladder's length/slice helpers (`_clen`, `_head_cp`, `_tail_cp`) take a pure-bash path for ASCII but shell out to perl for a non-ASCII value, so truncating a multibyte directory or branch name costs a few more: the helpers exist because bash counts bytes rather than codepoints outside a UTF-8 locale, which silently under-sheds and cuts characters in half. An ASCII render at any width still costs ~2.

`WIDE_GLYPH_MARGIN` (env `STATUSLINE_GLYPH_MARGIN`, default 3) keeps a small real-terminal cushion for Nerd Font glyphs that render double-width; see `KNOWN_ISSUES.md`.

### Rate bars and pace marker

`STATUSLINE_PACE` is `marker` (default, also `1`) | `arrow` | `0`. `pace_cells`
must round exactly like `make_bar`'s fill (floor, minimum 1), or the marker can
contradict the fill. Tiers without bars (minimal, phone) keep the arrows. Bars
are measured at 5 cells; after tier, cache and timer selection they grow into
the measured remainder up to `STATUSLINE_BAR_WIDTH`, by exact arithmetic (every
bar glyph is one column). They must never displace another segment. A theme
using one glyph for both fill and track must set `BAR_TRACK`; elsewhere it
falls back to `L2_DIM`. The classic goldens run with `STATUSLINE_PACE=arrow
STATUSLINE_BAR_WIDTH=5`, which must stay byte-identical.

### Theme rendering tokens

`statusline.sh --list-themes` is the chooser's source of names. Theme precedence
is the environment (including an explicitly empty value), then the first line
of `$XDG_CONFIG_HOME/cc-statusline/theme`, then `mono-auto`; unknown values and
the `default` alias choose `mono-auto`. With no explicit choice, an existing
color-overrides file selects `classic` for migration compatibility. Whitespace is stripped from the file using bash builtins. Tests isolate
the theme file alongside the layout file. The chooser resolves the same dev
override as the brew wrapper and previews with scratch HOME/config/caches,
disabled fetchers and pinned time. `install.sh` retains old-tag rollback by
removing the chooser when that archived tag predates it.

`STATUSLINE_THEME` selects a palette in one block, followed by a derive step
for background resets, caps and separators. Classic tokens must reproduce the
original bytes, including escape spelling and order. Only `classic` and
`hue-dark` read project color overrides. Flat themes reuse the original line-1
builder; segmented themes assemble every cap and join before measurement and
use the same truncation ladder. OSC 8 wrappers remain confined to fixed text
that is never sliced (status glyphs and the update notice).

Per-role inks are optional tokens that default to the style's shared ink, so
older themes keep their bytes: `L1_HANDLE_FG`, `L1_BRANCH_FG`, `L1_DIRTY_FG`
(flat builder) and `SEG_HANDLE_FG`, `SEG_TOPIC_FG`, `SEG_DIRTY_FG` (segmented
builder). `L2_PLAIN=1` keeps line 2 unboxed with a separator-colored rule in
any style. Mono (the default) and Lumen paint no line-2 background, so their
text colors must stay readable on an unknown terminal background.

`mono-auto` and `tokyo-auto` follow OS appearance, with a private atomic `epoch|dark/light`
cache and a 60-second TTL. Hot reads use builtin `read` and the existing NOW;
future or malformed records are stale. Probes use a two-second timeout and
cache failures as dark. The chooser uses the same `--resolve-theme NAME`
path. Tests always set `CC_STATUSLINE_APPEARANCE` and a private
`CC_STATUSLINE_APPEARANCE_CACHE`, never read real OS appearance.

Synthwave's single perl gradient pass runs after all width decisions and
padding. It adds only zero-width background SGRs and preserves OSC 8 and other
SGRs. The explicit `48;2;26;16;51` service surface survives the pass; its cells
skip the gradient until the next reset/background, without changing indices. Its output is already expanded, so print it with `%s`, never a second
`%b`. Do not move the gradient before measurement or add visible characters
after measured assembly. Regular `task ci` runs every theme on representative fixtures at 110/50 columns
and COLUMNS=40, plus a four-column phone sweep and exact boundary columns.
Byte identity, content, status, pace, held-context and gradient checks stay in
full. `task test-themes-full` runs all fixtures at 130/110/80/50/30 columns,
COLUMNS=40 and a one-column 20-60 sweep in both locales. Run it when changing
theme tokens or layout assembly; it is opt-in so ordinary CI stays bounded.
Keep `WIDTH_SLOP=0`.

## Session name and title (both native, no hook)

Line 1 leads with two identifiers that come straight from Claude Code, sourced in `statusline.sh` (grep `SESSION_HANDLE` and `SESSION_TITLE`):

- **`@handle`** (`SESSION_HANDLE`): the addressable name peers message (`SendMessage({to})`), e.g. `@uzi-60`. Read from Claude Code's per-session registry `~/.claude/sessions/<pid>.json`, selecting the file whose `.sessionId` matches the stdin `.session_id` and taking `.name`. This covers both the auto-derived handle and a `/rename` value. **This registry is an UNDOCUMENTED internal file** (verified against Claude Code 2.1.233: `.sessionId`, `.name`, `.nameSource`, `.status`, `.messagingSocketPath`); its shape may change across versions, so the read is fully guarded and the handle just doesn't show on any miss. Toggle: `STATUSLINE_SESSION_NAME` (default 1). Test seam: `CC_STATUSLINE_SESSIONS_DIR`.
- **Title** (`SESSION_TITLE` -> `TOPIC`): the descriptive auto title from stdin `.session_name`. A registry entry with `.nameSource == "user"` and raw `.name == .session_name` marks a user rename; the same registry jq pass returns this flag even when the handle is hidden. Non-empty auto titles are stored atomically per charset-gated session id under `_state_dir/session-title/`, only when changed. Renamed sessions use the stored auto title, else no description. Empty frames preserve the cache. Toggle: `STATUSLINE_TOPIC` (default 1). Seam: `CC_STATUSLINE_TITLE_CACHE` overrides the cache directory; tests/previews always isolate it. Hot ASCII reads/normalization/comparison use builtins; the default cache path mirrors `_state_dir` using readonly UID.

**Repo-wide session counts** (`PEER_SEG`, toggle `STATUSLINE_PEERS`) follow the handle (or lead when it is hidden); phones place them after directory/branch. Counts are measured with line 1 and dropped whole after K8S on wide layouts, first on phones. Only `UPD_SEG` stays right-aligned. They read the same registry for every live session (`.pid` alive, `.status` busy/shell/idle, `.cwd` inside a `git worktree list` path), excluding `.entrypoint == "codex"` shims. The `?` state tails each idle peer's transcript, found by glob `~/.claude/projects/*/<sessionId>.jsonl`. Test seams: `CC_STATUSLINE_SESSIONS_DIR`, `CC_STATUSLINE_PROJECTS_DIR`. Verified: a running background subagent keeps a session `busy`; `shell` means background shells are still running after the turn (observed, undocumented). SGR 5 blink does not render in the statusline (tried and removed).

Keep handle identity separate from the remembered auto title. A user rename can replace both registry `.name` and stdin `.session_name`; it must not overwrite the stored description. Title retrieval has no transcript fallback. Sanitize/cap cache reads like native values (control-byte strip, 40 codepoints), then drop a description equal to the visible handle case-insensitively. Hidden handles do not suppress descriptions. Both still use the measured truncation ladder (`TOPIC`/`NAME`), and the tab title follows the selected description with directory fallback.

**History:** the title was previously synthesized by an opt-in `UserPromptSubmit` hook (`hooks/session-topic-capture.sh`) that called Claude Haiku and wrote `~/.claude/session-topics/<id>.txt`. That hook was removed once Claude Code exposed `.session_name` natively (no credential, transcript excerpt, or quota needed). If you see references to `session-topic-capture.sh`, `_strip_ctl`, or `session-topics/` in old commits/docs, they predate that removal.

## GitHub interaction notes

- Use the **`gh` CLI** for everything (releases, runs, settings). Never `tea`/`fj-ex`; those are Forgejo-only and the Codeberg repo is archived.
- Repo settings baseline (applied at migration, keep intact): `GITHUB_TOKEN` default read-only, SHA-pinning required for actions, secret scanning + push protection on, private vulnerability reporting on, branch protection on `main` blocking force-pushes and deletion (direct pushes still allowed).
- Renovate handles dependency/action bumps; do not also enable Dependabot version updates.

## What NOT to do

- **Don't add `Co-Authored-By: Claude` trailers** to commits. The maintainer prefers clean attribution.
- **Do not change the installed `refreshInterval` during theme work or recommend lowering it.** Theme choices apply on the next redraw; report the existing interval.
- **Don't use em dashes** in commit messages, code comments, or docs. Prefer commas, colons, or hyphens.
- **Don't reintroduce a bash width *estimate*.** Width is now measured with `measure_cols` before truncation (the deliberate v2.4.0 rebuild). If you touch truncation, keep it measurement-driven, re-validate every path in both locales, and keep `WIDTH_SLOP=0`. Don't paper over an overflow by bumping `WIDTH_SLOP` or `WIDE_GLYPH_MARGIN`.
- **Don't wrap truncation-ladder text in OSC 8 hyperlinks, and don't let `measure_cols` count them.** Since v3.1.0 the service-status glyphs are clickable via OSC 8 (`STATUSLINE_HYPERLINKS`, default on). Two invariants hold this together: (1) `measure_cols` (and the harness's `vis_cols`/`_strip_ansi`) strip the OSC 8 wrapper so a hyperlinked glyph stays zero-width, matching what a terminal renders. If you add a new escape family, teach both strippers or the width math will over-count by the URL length. (2) Only fixed text is ever wrapped (the status icons, and the update notice `⇡ X.Y.Z`, which is measured and dropped whole), never a component the truncation ladder can slice (`DIR`/`BRANCH`/`TOPIC`/`SESSION_HANDLE`/…) or `_head_cp`/`_tail_cp` would cut mid-escape and emit a broken link.
- **Don't defer effective-model detection past the Claude rate-cache block.** A GPT agent pane can report the Claude parent on stdin and its real GPT model only in the transcript. Extract and validate that transcript model once before any Claude cache/token scan/fetch, then reuse it for display correction; otherwise GPT panes touch the Claude rate cache before switching providers.
- **Don't read or duplicate GPT OAuth credentials.** GPT plan usage goes through the official Codex app server's read-only `account/rateLimits/read`; do not scrape Clodex/Keychain credentials, parse stale Codex rollout files, or spend an inference token to probe headers.
- **Don't show Claude Code's native dollar cost for GPT.** Claude Code applies Claude list prices to GPT token counts, so `cost.total_cost_usd` is not valid OpenAI billing. The approved replacement is only the GPT-5.6/6.1 Sol ChatGPT credit-equivalent estimate from `gpt-credits-fetch.sh`: published model-specific ChatGPT rates (5.6: 100/10/500; 6.1: 50/2.5/250 per million input/cached/output tokens), with 6.1 Fast/Ultrafast purchased-credit multipliers 2x/6x. No API USD conversion or long-context multiplier. Fail closed on unknown 6.1 speed and nonzero proxy cache creation; Codex has no separate cache-write charge, but the proxy field's input-token relationship is unverified.
- **Don't push directly to `main` without CI green.** The maintainer pushed v2.1.0/v2.1.1 in quick succession and burned several CI cycles diagnosing failures. Always verify the test harness passes locally (including `LC_ALL=C`) before tagging.
- **Don't bypass `install.sh`'s `git archive` flow** by using `git checkout vX.Y.Z` again. v2.1.0's installer mutated the user's working tree; v2.1.0 → v2.1.0 (later commit) fixed it to use `git archive` so the working tree stays clean. Don't regress.
- **Don't commit the `images/` PNG without first checking it's the current screenshot.** The maintainer's blog post and the README share the same image. If you're updating one, update both.
