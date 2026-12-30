#!/usr/bin/env bash
# cc-statusline test harness
#
# For each fixture in tests/fixtures/, pipe it through statusline.sh and assert:
#   - exit code is 0
#   - stdout has exactly 2 lines
#   - each visible line is within STATUSLINE_WIDTH + WIDTH_SLOP columns
#     (the script truncates against the same ANSI-aware codepoint count this
#      harness measures, so WIDTH_SLOP defaults to 0)
#   - stderr is empty
#
# Run from anywhere; resolves the repo root from this script's location.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
STATUSLINE="$REPO_DIR/statusline.sh"
FIXTURES="$SCRIPT_DIR/fixtures"

# Default safe width matches statusline.sh's default
SAFE_WIDTH="${STATUSLINE_WIDTH:-110}"
export STATUSLINE_WIDTH="$SAFE_WIDTH"
# Tolerance for the script's width measurement vs the harness's. The statusline
# now drives all truncation off the same ANSI-aware codepoint count this harness
# uses (measure_cols == vis_cols), so no slop is needed: the script targets
# SAFE_WIDTH - WIDE_GLYPH_MARGIN and never exceeds SAFE_WIDTH. Overridable for
# debugging.
WIDTH_SLOP="${WIDTH_SLOP:-0}"

# Run from a scratch directory so the cwd-derived git/k8s state of the
# test runner doesn't leak into output. Also unset KUBECONFIG so the
# kubectl-current-context lookup returns nothing.
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/cc-statusline-test.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
export KUBECONFIG=/dev/null
unset GIT_DIR GIT_WORK_TREE
# Disposable repositories must not spawn persistent Git filesystem monitors.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
# The statusline now narrows SAFE_WIDTH to the viewport when Claude Code exports
# COLUMNS (v2.1.153+). A runner that happens to export it would silently shrink
# every fixture's budget (and flip the phone layout on), so drop it here; the
# phone-layout tests below set it explicitly per run.
unset COLUMNS LINES STATUSLINE_THEME STATUSLINE_PACE STATUSLINE_BAR_WIDTH
export CC_STATUSLINE_APPEARANCE=dark CC_STATUSLINE_APPEARANCE_CACHE="$SCRATCH/appearance"
# Baseline assertions protect the unchanged Classic palette. The theme suite
# independently covers the new default and every selectable palette.
if [ "${STATUSLINE_TEST_SCOPE:-}" = base ]; then export STATUSLINE_THEME=classic; fi
# Isolate the layout override file ($XDG_CONFIG_HOME/cc-statusline/layout): the
# maintainer's own file must not decide which layout the fixtures render.
export XDG_CONFIG_HOME="$SCRATCH/xdg-empty"
# An ambient token (harness run from inside a CLAUDE_CODE_OAUTH_TOKEN session)
# would silently switch the account-keyed rate-limits cache path; drop it so
# the rl-account-keyed test controls the token explicitly.
unset CLAUDE_CODE_OAUTH_TOKEN
# ...and the runner's ancestors may hold one too: no ancestor walk, except in
# the tests that exercise it (CC_STATUSLINE_TOKEN_SCAN=1 there).
export CC_STATUSLINE_TOKEN_SCAN=0
# Badges read the config CLAUDE_CONFIG_DIR names: never the runner's own.
unset CLAUDE_CONFIG_DIR
# A suite run from inside a claudish session must not reserve its suffix.
unset CLAUDISH_TOKEN_FILE

# Isolate the service-status cache and fetcher from the host. The
# statusline reads CC_STATUSLINE_SVC_CACHE / CC_STATUSLINE_SVC_FETCH env
# vars (added in v2.1.x) to avoid touching /tmp/claude-service-status or
# spawning a real curl in the background during tests.
export CC_STATUSLINE_SVC_CACHE="$SCRATCH/svc-cache"
export CC_STATUSLINE_SVC_FETCH="$SCRATCH/no-such-fetcher.sh"
export CC_STATUSLINE_CODEX_SVC_CACHE="$SCRATCH/codex-svc-cache"
export CC_STATUSLINE_CODEX_SVC_FETCH="$SCRATCH/no-such-codex-status-fetcher.sh"
# Same isolation for the usage fetchers: non-executable paths ensure a render
# can never hit Anthropic or launch the real Codex app server during tests.
export CC_STATUSLINE_RL_FETCH="$SCRATCH/no-such-usage-fetcher.sh"
export CC_STATUSLINE_GPT_FETCH="$SCRATCH/no-such-codex-fetcher.sh"
export CC_STATUSLINE_GPT_CREDITS_FETCH="$SCRATCH/no-such-credit-fetcher.sh"
# Same for the update check: a scratch cache (absent unless a test seeds it, so
# no fixture ever shows the indicator) and a non-executable fetcher path so a
# render never hits api.github.com during tests.
export CC_STATUSLINE_UPDATE_CACHE="$SCRATCH/update-cache"
export CC_STATUSLINE_UPDATE_FETCH="$SCRATCH/no-such-update-fetcher.sh"
# GPT context-hold snapshot: a scratch path so no render (fixture or test)
# reads or writes the real per-session snapshot in the runtime dir. The
# context-hold tests below point each case at its own path.
export CC_STATUSLINE_CTX_CACHE="$SCRATCH/ctx-snapshot"
export CC_STATUSLINE_TITLE_CACHE="$SCRATCH/session-titles"
# Context export: off unless a test enables it (Claude Code may export the
# toggle into this shell), and never the real XDG state dir.
unset STATUSLINE_CTX_EXPORT
export CC_STATUSLINE_CTX_EXPORT_DIR="$SCRATCH/ctx-export"

# Pin the clock so rate-limit reset countdowns and pace arrows are
# deterministic across runs and locales. Fixtures with future resets_at are
# authored relative to this epoch. Fixtures with resets_at=0 are unaffected.
export CC_STATUSLINE_NOW=1700000000
# Disable the profile badge so the runner's ~/.claude/profile-labels.json
# (present on the maintainer's machine, absent in CI) can't change line-2
# width between environments.
export STATUSLINE_PROFILE=0
# Same for the ccswap badge: never read the runner's real ccswap roster.
export STATUSLINE_CCSWAP=0
export CC_STATUSLINE_CCSWAP_DIR="$SCRATCH/no-ccswap"
# Isolate HOME. The effort level falls back to `jq .effortLevel
# ~/.claude/settings.json`, so the runner's own setting changes line 2's base
# width (xhigh is 5 columns, medium is 6). That used to be cosmetic; since the
# layout tier is chosen from the MEASURED base width, the runner's settings can
# now flip a decision the tests assert on, which is how a suite passes locally
# and fails in CI. Tests that need a real HOME set it themselves.
export HOME="$SCRATCH/home"
mkdir -p "$HOME/.claude"
# Same leak through the env: Claude Code exports CLAUDE_EFFORT to every child,
# so a suite run from inside a session would render that session's effort.
unset CLAUDE_EFFORT

pass=0
fail=0
errors=()

vis_cols() {
    # Use perl with explicit UTF-8 decoding so column counting is independent
    # of the runner's locale. `wc -m` falls back to byte-counting under C
    # locale, which inflates the count for multi-byte chars (▰▱│ etc.).
    perl -e '
        use Encode qw(decode);
        my $s = do { local $/; <STDIN> };
        $s =~ s/\e\]8;;.*?(?:\a|\e\\)//g;   # OSC 8 hyperlink open/close (zero width)
        $s =~ s/\e\[[0-9;]*m//g;
        $s =~ s/\n+$//;
        my $decoded = decode("UTF-8", $s, Encode::FB_DEFAULT);
        print length($decoded);
    '
}

_render_contract() {  # stdout file, stderr file, exit status, width budget
    local stdout_file="$1" stderr_file="$2" rc="$3" max_allowed="$4"
    if [ "$rc" -ne 0 ]; then fail_reasons+=("exit code $rc"); fi
    if [ -s "$stderr_file" ]; then fail_reasons+=("non-empty stderr: $(head -1 "$stderr_file")"); fi
    # One UTF-8/ANSI pass counts rows and finds the widest line. This is the
    # same codepoint contract as vis_cols, without per-line process pipelines.
    local line_count cols lineno
    read -r line_count cols lineno < <(perl -e '
        use Encode qw(decode);
        open my $fh, "<", $ARGV[0] or exit 1;
        my $s = do { local $/; <$fh> } // "";
        my $rows = () = $s =~ /\n/g;
        $s =~ s/\e\]8;;.*?(?:\a|\e\\)//g;
        $s =~ s/\e\[[0-9;]*m//g;
        my ($max, $line, $index) = (0, 0, 0);
        for my $raw (split /\n/, $s) {
            ++$index;
            my $width = length(decode("UTF-8", $raw, Encode::FB_DEFAULT));
            ($max, $line) = ($width, $index) if $width > $max;
        }
        print "$rows $max $line\n";
    ' "$stdout_file" 2>/dev/null)
    line_count=${line_count:-0}; cols=${cols:-0}; lineno=${lineno:-0}
    if [ "$line_count" -ne 2 ]; then fail_reasons+=("expected 2 stdout lines, got $line_count"); fi
    if [ "$cols" -gt "$max_allowed" ]; then
        fail_reasons+=("line $lineno is $cols cols (> ${max_allowed} = SAFE_WIDTH+${WIDTH_SLOP})")
    fi
}

run_one() {
    local fixture="$1"
    local name
    name=${fixture##*/}; name=${name%.json}

    # Per-fixture shared rate-limits cache: an empty scratch path so a fixture
    # with rate_limits (which now writes the cache) cannot leak account-wide
    # bars into a later fixture that has none (e.g. 03-no-rate-limits). Seeded
    # cross-snapshot behavior is exercised by rate_limit_cache_tests below.
    export CC_STATUSLINE_RL_CACHE="$SCRATCH/$name.rl-cache"

    local stdout_file="$SCRATCH/$name.out"
    local stderr_file="$SCRATCH/$name.err"

    # Materialize a companion transcript into the scratch dir so a fixture can
    # set "transcript_path" to a relative "<name>.transcript.jsonl" and have it
    # resolve at runtime (the statusline runs with cwd=$SCRATCH). Mirrors the
    # service-cache scratch isolation above; used by the agent-pane model test.
    local companion="$FIXTURES/$name.transcript.jsonl"
    [ -f "$companion" ] && cp "$companion" "$SCRATCH/$name.transcript.jsonl"

    (cd "$SCRATCH" && bash "$STATUSLINE" <"$fixture" >"$stdout_file" 2>"$stderr_file")
    local rc=$?

    local fail_reasons=()

    _render_contract "$stdout_file" "$stderr_file" "$rc" "$((SAFE_WIDTH + WIDTH_SLOP))"

    # Optional content assertion: <name>.expect-l2 holds a substring that line 2
    # (ANSI-stripped) must contain. Used to prove the transcript-derived model
    # name actually reaches line 2, not just that the render stays within width.
    local expect_file="$FIXTURES/$name.expect-l2"
    if [ -f "$expect_file" ] && [ "${THEME_MATRIX:-0}" != "1" ]; then
        local want line2 stripped
        want=$(cat "$expect_file")
        line2=$(sed -n '2p' "$stdout_file")
        stripped=$(printf '%s' "$line2" | perl -pe 's/\e\[[0-9;]*m//g' 2>/dev/null)
        case "$stripped" in
            *"$want"*) : ;;
            *) fail_reasons+=("line 2 missing expected substring: $want") ;;
        esac
    fi

    if [ ${#fail_reasons[@]} -eq 0 ]; then
        printf '  PASS  %s\n' "${TEST_CASE_LABEL:-$name}"
        pass=$((pass + 1))
    else
        printf '  FAIL  %s\n' "${TEST_CASE_LABEL:-$name}"
        for r in "${fail_reasons[@]}"; do
            printf '          - %s\n' "$r"
            errors+=("${TEST_CASE_LABEL:-$name}: $r")
        done
        fail=$((fail + 1))
    fi
}

# ── Rate-limit shared-cache tests ──────────────────────────────────────────
# Beyond the generic width/exit checks, these pre-seed the cache and assert
# WHICH snapshot the render displays on line 2, and (for writes) what the cache
# holds afterward. Run in-harness so test-c-locale exercises them in both
# locales too. Times are pinned via CC_STATUSLINE_NOW (exported above) so the
# reset countdowns are deterministic.
_strip_ansi() { perl -pe 's/\e\]8;;.*?(?:\a|\e\\)//g; s/\e\[[0-9;]*m//g' 2>/dev/null; }
_rl_l2() { sed -n '2p' "$1" | _strip_ansi; }
_has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# Detached fetchers can start late on a loaded runner. Poll for at most 2.5s
# instead of guessing that one fixed sleep is long enough.
_wait_for_content() {  # path exact-content
    local path="$1" expected="$2" got
    for _ in {1..50}; do
        got=""; [ -f "$path" ] && got=$(head -1 "$path" 2>/dev/null)
        [ "$got" = "$expected" ] && return 0
        sleep 0.05
    done
    return 1
}
_stays_absent() {  # one or more paths, observed for the same bounded interval
    local path
    for _ in {1..50}; do
        for path in "$@"; do [ -e "$path" ] && return 1; done
        sleep 0.05
    done
    return 0
}
_stays_content() {  # path exact-content, observed for the same bounded interval
    local path="$1" expected="$2" got
    for _ in {1..50}; do
        got=""; [ -f "$path" ] && got=$(head -1 "$path" 2>/dev/null)
        [ "$got" = "$expected" ] || return 1
        sleep 0.05
    done
    return 0
}

# Emit a stdin JSON payload with the given rate limits (short cwd, no git).
_rl_json() {
    printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},'
    printf '"cwd":"/home/test/rl","context_window":{"remaining_percentage":50,'
    printf '"context_window_size":1000000},"cost":{"total_duration_ms":300000},'
    printf '"session_id":"rl-test","rate_limits":'
    printf '{"five_hour":{"used_percentage":%s,"resets_at":%s},' "$1" "$2"
    printf '"seven_day":{"used_percentage":%s,"resets_at":%s}}}' "$3" "$4"
}
# A REALISTIC payload: rate limits plus a cost readout, so line 2's wide base is
# as wide as a real session's. The viewport-band defect is invisible to a bare
# payload, whose base fits in widths where a real one does not.
_rl_json_rich() {
    printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},'
    printf '"cwd":"/home/test/rl","context_window":{"remaining_percentage":50,'
    printf '"context_window_size":1000000},'
    printf '"cost":{"total_duration_ms":300000,"total_cost_usd":12.34},'
    printf '"session_id":"rl-rich","rate_limits":'
    printf '{"five_hour":{"used_percentage":15,"resets_at":1700009660},'
    printf '"seven_day":{"used_percentage":2,"resets_at":1700361000}}}'
}
# Same payload but with NO rate_limits object at all.
_rl_json_norl() {
    printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},'
    printf '"cwd":"/home/test/rl","context_window":{"remaining_percentage":50,'
    printf '"context_window_size":1000000},"cost":{"total_duration_ms":300000},'
    printf '"session_id":"rl-test-norl"}'
}

_rl_pass() { printf '  PASS  %s\n' "$1"; pass=$((pass + 1)); }
_rl_fail() {
    printf '  FAIL  %s\n' "$1"
    printf '          - %s\n' "$2"
    errors+=("$1: $2")
    fail=$((fail + 1))
}

rate_limit_cache_tests() {
    printf '\n'
    printf 'rate-limit shared-cache tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local cache out err l2 name
    local scenario seed expected json width expect_five expected_cache
    for scenario in native-weekly native-unshared native-replaces-legacy fetched-weekly-fresh fetched-weekly-stale keyed-weekly-stale weekly-fallback both-windows stale-native-weekly newer-native-unexpired; do
        name="claude-$scenario"; cache="$SCRATCH/$name.cache"
        out="$SCRATCH/$name.out"; err="$SCRATCH/$name.err"
        json=$(_rl_json 15 1700010000 2 1700010000)
        seed=""; expected=83; expect_five=0; expected_cache="||83|1700200000"
        case "$scenario" in
            native-weekly|native-unshared|native-replaces-legacy)
                json=$(printf '%s' "$json" | jq '.rate_limits |= {seven_day: {used_percentage: 83, resets_at: 1700200000}}')
                [ "$scenario" = native-replaces-legacy ] && seed='88|1699999900|40|1700200000' ;;
            fetched-weekly-fresh) seed='||83|1700200000|1699999990' ;;
            fetched-weekly-stale)
                seed='||83|1700200000|1699000000'
                json=$(_rl_json 55 1700009000 90 1700200000)
                expected=90; expect_five=1; expected_cache='55|1700009000|90|1700200000' ;;
            keyed-weekly-stale) seed='||83|1700200000|1699000000' ;;
            stale-native-weekly|newer-native-unexpired)
                seed='55|1700009000|35|1800000000'
                json=$(_rl_json 0 0 30 1800000000)
                json=$(printf '%s' "$json" | jq 'del(.rate_limits.five_hour)')
                [ "$scenario" = newer-native-unexpired ] \
                    && json=$(printf '%s' "$json" | jq '.rate_limits.seven_day.used_percentage = 40')
                expected=35; expect_five=1; expected_cache="$seed" ;;
            weekly-fallback) seed='||83|1700200000'; json=$(_rl_json_norl) ;;
            both-windows) expected=2; expect_five=1; expected_cache='15|1700010000|2|1700010000' ;;
        esac
        if [ "$scenario" = keyed-weekly-stale ]; then
            cache="$SCRATCH/$name-state/cc-statusline-$(id -u)/rate-limits-weekly"
            mkdir -p "${cache%/*}"
        fi
        # Exercise the existing candidate measurement on both wide and phone
        # layouts without changing any width or truncation rules.
        for width in 130 46; do
            rm -f "$cache"
            [ -n "$seed" ] && printf '%s\n' "$seed" >"$cache"
            (
                cd "$SCRATCH" || exit 1
                export STATUSLINE_WIDTH="$width" CC_STATUSLINE_RL_CACHE="$cache"
                if [ "$scenario" = keyed-weekly-stale ]; then
                    export CC_STATUSLINE_RL_CACHE="" CC_STATUSLINE_RL_KEY=weekly
                    export XDG_RUNTIME_DIR="$SCRATCH/$name-state"
                elif [ "$scenario" = native-unshared ]; then
                    export STATUSLINE_RL_SHARE=0
                fi
                printf '%s' "$json" | bash "$STATUSLINE"
            ) >"$out" 2>"$err"
            l2=$(_rl_l2 "$out")
            if [ -s "$err" ]; then _rl_fail "$name-$width" "non-empty stderr: $(head -1 "$err")"
            elif ! _has "$l2" "$expected%" || ! _has "$l2" "7d"; then
                _rl_fail "$name-$width" "weekly data missing: $l2"
            elif [ "$expect_five" = 0 ] && _has "$l2" "5h"; then
                _rl_fail "$name-$width" "absent 5h resurrected: $l2"
            elif [ "$expect_five" = 1 ] && ! _has "$l2" "5h"; then
                _rl_fail "$name-$width" "present 5h hidden: $l2"
            elif [ "$scenario" != native-unshared ] \
                && [[ "$(head -1 "$cache")" != "$expected_cache"* ]]; then
                _rl_fail "$name-$width" "weekly cache lost absence: $(head -1 "$cache")"
            elif [ "$(wc -l <"$out" | tr -d ' ')" != 2 ] || [ "$(sed -n '2p' "$out" | vis_cols)" -gt "$width" ]; then
                _rl_fail "$name-$width" "invalid output shape or width"
            else _rl_pass "$name-$width"; fi
        done
    done

    # 1. Cache strictly fresher (later 5h reset) than stdin -> cache displayed,
    #    and the fresher cache is NOT clobbered by the staler stdin.
    name="rl-cache-wins"; cache="$SCRATCH/rl1.cache"
    out="$SCRATCH/rl1.out"; err="$SCRATCH/rl1.err"
    printf '88|1700018000|40|1700200000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 15 1700010000 2 1700010000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "88%" || ! _has "$l2" "40%"; then
        _rl_fail "$name" "expected cached 88%/40% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "88|1700018000|40|1700200000" ]; then
        _rl_fail "$name" "fresher cache was clobbered: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 2. Stdin strictly fresher -> stdin displayed AND cache refreshed.
    name="rl-stdin-wins"; cache="$SCRATCH/rl2.cache"
    out="$SCRATCH/rl2.out"; err="$SCRATCH/rl2.err"
    printf '10|1700005000|5|1700100000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 60 1700020000 30 1700300000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "60%" || ! _has "$l2" "30%"; then
        _rl_fail "$name" "expected stdin 60%/30% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "60|1700020000|30|1700300000" ]; then
        _rl_fail "$name" "cache not refreshed from stdin: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 3. Malformed cache is ignored (stdin displayed) and overwritten.
    name="rl-malformed-cache"; cache="$SCRATCH/rl3.cache"
    out="$SCRATCH/rl3.out"; err="$SCRATCH/rl3.err"
    printf 'garbage|not|numeric|here\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 42 1700009000 7 1700099000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "42%" || ! _has "$l2" "7%"; then
        _rl_fail "$name" "expected stdin 42%/7% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "42|1700009000|7|1700099000" ]; then
        _rl_fail "$name" "malformed cache not overwritten: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 4. STATUSLINE_RL_SHARE=0 disables the feature: stdin shown, cache untouched
    #    even though it holds fresher values.
    name="rl-share-disabled"; cache="$SCRATCH/rl4.cache"
    out="$SCRATCH/rl4.out"; err="$SCRATCH/rl4.err"
    printf '88|1700018000|40|1700200000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 15 1700010000 2 1700010000 \
        | STATUSLINE_RL_SHARE=0 CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) \
        >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "15%" || ! _has "$l2" "2%"; then
        _rl_fail "$name" "expected stdin 15%/2% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "88|1700018000|40|1700200000" ]; then
        _rl_fail "$name" "cache mutated while sharing disabled: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 5. Cache fills the gap: stdin has NO rate limits, cache does -> cached bars
    #    render.
    name="rl-fills-gap"; cache="$SCRATCH/rl5.cache"
    out="$SCRATCH/rl5.out"; err="$SCRATCH/rl5.err"
    printf '55|1700016000|22|1700150000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json_norl \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "55%" || ! _has "$l2" "22%"; then
        _rl_fail "$name" "expected cached 55%/22% on line 2, got: $l2"
    else _rl_pass "$name"; fi

    # 6. Empty cache (nonexistent path) + stdin rate limits -> stdin seeds it.
    name="rl-seed-empty"; cache="$SCRATCH/rl6.cache"
    out="$SCRATCH/rl6.out"; err="$SCRATCH/rl6.err"
    rm -f "$cache"
    ( cd "$SCRATCH" && _rl_json 33 1700007000 11 1700077000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "33%" || ! _has "$l2" "11%"; then
        _rl_fail "$name" "expected stdin 33%/11% on line 2, got: $l2"
    elif [ "$(cat "$cache" 2>/dev/null)" != "33|1700007000|11|1700077000" ]; then
        _rl_fail "$name" "empty cache not seeded from stdin: $(cat "$cache" 2>/dev/null)"
    else _rl_pass "$name"; fi

    # 7. Corrupted-but-numeric cache percentages are re-clamped to [0,100] on
    #    read: a tampered fresher cache must never render "999%"/a full bar.
    name="rl-clamp-cached-pct"; cache="$SCRATCH/rl7.cache"
    out="$SCRATCH/rl7.out"; err="$SCRATCH/rl7.err"
    printf '999|1700018000|888|1700200000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 15 1700010000 2 1700010000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "999%" || _has "$l2" "888%"; then
        _rl_fail "$name" "out-of-range cached pct not clamped: $l2"
    elif ! _has "$l2" "100%"; then
        _rl_fail "$name" "expected clamped 100% on line 2, got: $l2"
    else _rl_pass "$name"; fi

    # 8. An over-length field (>=4-digit pct) voids the whole line: stdin is
    #    shown and the corrupt cache is overwritten (no stderr from arithmetic).
    name="rl-overlong-void"; cache="$SCRATCH/rl8.cache"
    out="$SCRATCH/rl8.out"; err="$SCRATCH/rl8.err"
    printf '9999|1700018000|40|1700200000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 15 1700010000 2 1700010000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "15%" || ! _has "$l2" "2%"; then
        _rl_fail "$name" "expected stdin 15%/2% after voiding corrupt cache, got: $l2"
    elif [ "$(cat "$cache")" != "15|1700010000|2|1700010000" ]; then
        _rl_fail "$name" "corrupt cache not overwritten from stdin: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 9. An oversized STDIN resets_at (past intmax) must not spill "integer
    #    expected" out of the compare: it normalizes to 0, and with a seeded
    #    (fresher) cache the render stays clean and shows the cached snapshot.
    name="rl-huge-stdin-reset"; cache="$SCRATCH/rl9.cache"
    out="$SCRATCH/rl9.out"; err="$SCRATCH/rl9.err"
    printf '20|1700005000|10|1700100000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 40 999999999999999999999999999999 20 1700099000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "20%" || ! _has "$l2" "10%"; then
        _rl_fail "$name" "expected cached 20%/10% on line 2, got: $l2"
    else _rl_pass "$name"; fi

    # 10. Core rollover rule in isolation: a NEW window (LOWER used% but LATER
    #     resets_at) must beat an OLD-window cache (higher used%, earlier
    #     resets_at). Locks "later resets_at wins over higher pct" so a fresh
    #     window's low numbers are never masked by the prior window's high ones.
    #     rl-cache-wins can't prove this: there the winner is higher on BOTH.
    name="rl-later-reset-beats-pct"; cache="$SCRATCH/rl10.cache"
    out="$SCRATCH/rl10.out"; err="$SCRATCH/rl10.err"
    printf '90|1700010000|80|1700100000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 5 1700020000 3 1700300000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "90%" || _has "$l2" "80%"; then
        _rl_fail "$name" "old-window cache masked the new window: $l2"
    elif ! _has "$l2" "5%" || ! _has "$l2" "3%"; then
        _rl_fail "$name" "expected new-window 5%/3% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "5|1700020000|3|1700300000" ]; then
        _rl_fail "$name" "cache not rewritten with new-window snapshot: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 11. Account keying + isolation: a session launched with
    #     CLAUDE_CODE_OAUTH_TOKEN uses its own cache file (rate-limits-<cksum>)
    #     and displays ONLY that file's fetched numbers, never the stdin
    #     rate_limits (which Claude Code serves from the account-agnostic shared
    #     cache and can belong to another account). Exercises the DEFAULT path
    #     (blank CC_STATUSLINE_RL_CACHE) via a scratch XDG_RUNTIME_DIR.
    name="rl-account-keyed"
    local state="$SCRATCH/rl11-state" statedir tok tokhash
    out="$SCRATCH/rl11.out"; err="$SCRATCH/rl11.err"
    mkdir -p "$state"
    statedir="$state/cc-statusline-$(id -u)"
    tok="sk-ant-oat01-test-token"
    tokhash=$(printf '%s' "$tok" | cksum | cut -d' ' -f1)
    # Default (token-less) account seeds the unsuffixed cache from stdin.
    ( cd "$SCRATCH" && _rl_json 15 1700010000 2 1700010000 \
        | XDG_RUNTIME_DIR="$state" CC_STATUSLINE_RL_CACHE="" CC_STATUSLINE_RL_KEY="" \
          bash "$STATUSLINE" ) >/dev/null 2>"$err"
    # The token account's own fetched line (5-field, stamp within TTL), written
    # as if by claude-usage-fetch.sh into ITS OWN keyed cache.
    mkdir -p "$statedir"
    printf '90|1700018000|70|1700200000|1699999990\n' > "$statedir/rate-limits-$tokhash"
    # Token render: stdin carries a DIFFERENT (polluting) account's 33%/11%.
    # Must display its own 90%/70%, never let stdin in, never rewrite the cache,
    # and never touch the unsuffixed (keychain) cache.
    ( cd "$SCRATCH" && _rl_json 33 1700007000 11 1700077000 \
        | XDG_RUNTIME_DIR="$state" CC_STATUSLINE_RL_CACHE="" \
          CLAUDE_CODE_OAUTH_TOKEN="$tok" bash "$STATUSLINE" ) >"$out" 2>>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "33%" || _has "$l2" "11%"; then
        _rl_fail "$name" "polluting stdin leaked into token session: $l2"
    elif ! _has "$l2" "90%" || ! _has "$l2" "70%"; then
        _rl_fail "$name" "expected own fetched 90%/70% on line 2, got: $l2"
    elif [ "$(cat "$statedir/rate-limits-$tokhash" 2>/dev/null)" != "90|1700018000|70|1700200000|1699999990" ]; then
        _rl_fail "$name" "token keyed cache clobbered: $(cat "$statedir/rate-limits-$tokhash" 2>/dev/null)"
    elif [ "$(cat "$statedir/rate-limits" 2>/dev/null)" != "15|1700010000|2|1700010000" ]; then
        _rl_fail "$name" "unsuffixed cache polluted or missing: $(cat "$statedir/rate-limits" 2>/dev/null)"
    else _rl_pass "$name"; fi

    # 12. Ancestor env scan: Claude Code consumes CLAUDE_CODE_OAUTH_TOKEN, so
    #     the statusline's OWN env lacks it; the key must come from an
    #     ancestor's exec-time environment (/proc/PID/environ or ps eww). With
    #     the token's own fetched line pre-seeded in the keyed cache, a render
    #     whose token lives only in an ancestor must resolve that keyed cache
    #     (show 90%/70%) and still ignore the polluting stdin. The intermediate
    #     `bash -c` holds the token at exec, then strips it from the statusline's
    #     env with `env -u`, mirroring the real process tree. The trailing
    #     `exit $?` stops bash -c from tail-exec'ing into env (which would
    #     collapse the chain and leave no token-bearing ancestor).
    name="rl-ancestor-env-scan"
    out="$SCRATCH/rl12.out"; err="$SCRATCH/rl12.err"
    mkdir -p "$statedir"
    printf '90|1700018000|70|1700200000|1699999990\n' > "$statedir/rate-limits-$tokhash"
    ( cd "$SCRATCH" && _rl_json 33 1700007000 11 1700077000 \
        | XDG_RUNTIME_DIR="$state" CC_STATUSLINE_RL_CACHE="" CC_STATUSLINE_TOKEN_SCAN=1 \
          CLAUDE_CODE_OAUTH_TOKEN="$tok" \
          bash -c 'env -u CLAUDE_CODE_OAUTH_TOKEN bash "$1"; exit $?' _ "$STATUSLINE" ) \
        >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "33%" || _has "$l2" "11%"; then
        _rl_fail "$name" "polluting stdin leaked despite ancestor-scanned key: $l2"
    elif ! _has "$l2" "90%" || ! _has "$l2" "70%"; then
        _rl_fail "$name" "expected ancestor-keyed 90%/70% on line 2, got: $l2"
    else _rl_pass "$name"; fi

    # 13. Fresh AUTHORITATIVE cache (5th field = fetch stamp within TTL) beats
    #     stdin even when stdin would win the freshness compare (later resets,
    #     higher pct): the fetched snapshot is the account's own API view while
    #     stdin can carry another account's numbers. Cache must not be
    #     overwritten either. Stamp 1699999990 is 10s before the pinned clock.
    name="rl-auth-overrides-stdin"; cache="$SCRATCH/rl13.cache"
    out="$SCRATCH/rl13.out"; err="$SCRATCH/rl13.err"
    printf '10|1700005000|5|1700100000|1699999990\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 60 1700020000 30 1700300000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "10%" || ! _has "$l2" "5%"; then
        _rl_fail "$name" "expected authoritative 10%/5% on line 2, got: $l2"
    elif [ "$(cat "$cache")" != "10|1700005000|5|1700100000|1699999990" ]; then
        _rl_fail "$name" "authoritative line clobbered by stdin: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 14. STALE authoritative stamp (older than the TTL) demotes the line to a
    #     plain snapshot: normal freshness compare resumes, the fresher stdin is
    #     displayed and rewrites the cache (4-field, stamp dropped).
    name="rl-auth-stale-falls-back"; cache="$SCRATCH/rl14.cache"
    out="$SCRATCH/rl14.out"; err="$SCRATCH/rl14.err"
    printf '10|1700005000|5|1700100000|1699000000\n' > "$cache"
    ( cd "$SCRATCH" && _rl_json 60 1700020000 30 1700300000 \
        | CC_STATUSLINE_RL_CACHE="$cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "60%" || ! _has "$l2" "30%"; then
        _rl_fail "$name" "expected stdin 60%/30% after stale auth, got: $l2"
    elif [ "$(cat "$cache")" != "60|1700020000|30|1700300000" ]; then
        _rl_fail "$name" "stale auth line not replaced by stdin: $(cat "$cache")"
    else _rl_pass "$name"; fi

    # 15. Account-specific session (RL_KEY set) with a STALE fetched line (5th-
    #     field stamp older than the TTL) keeps showing ITS OWN numbers, unlike a
    #     keychain session (case 14) which falls back to the fresher stdin. For a
    #     keyed session the stdin belongs to the account-agnostic shared cache
    #     (possibly another account), so a stale reading of the RIGHT account
    #     still beats it, and the cache is not overwritten.
    name="rl-keyed-stale-keeps-own"
    local st15="$SCRATCH/rl15-state" sd15
    out="$SCRATCH/rl15.out"; err="$SCRATCH/rl15.err"
    sd15="$st15/cc-statusline-$(id -u)"; mkdir -p "$sd15"
    printf '12|1700005000|8|1700100000|1699000000\n' > "$sd15/rate-limits-acct15"
    ( cd "$SCRATCH" && _rl_json 60 1700020000 30 1700300000 \
        | XDG_RUNTIME_DIR="$st15" CC_STATUSLINE_RL_CACHE="" CC_STATUSLINE_RL_KEY="acct15" \
          bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "60%" || _has "$l2" "30%"; then
        _rl_fail "$name" "stdin leaked into keyed session with stale line: $l2"
    elif ! _has "$l2" "12%" || ! _has "$l2" "8%"; then
        _rl_fail "$name" "expected own stale 12%/8% on line 2, got: $l2"
    elif [ "$(cat "$sd15/rate-limits-acct15" 2>/dev/null)" != "12|1700005000|8|1700100000|1699000000" ]; then
        _rl_fail "$name" "stale keyed line overwritten: $(cat "$sd15/rate-limits-acct15" 2>/dev/null)"
    else _rl_pass "$name"; fi

    # 16. Account-specific session with NO fetched line yet must show NO rate
    #     bars rather than the wrong account's stdin numbers, and must NOT seed
    #     its keyed cache from stdin (the old seed-from-stdin behavior is exactly
    #     how the keychain numbers first polluted a token cache).
    name="rl-keyed-no-fetch-blank"
    local st16="$SCRATCH/rl16-state" sd16
    out="$SCRATCH/rl16.out"; err="$SCRATCH/rl16.err"
    sd16="$st16/cc-statusline-$(id -u)"; mkdir -p "$sd16"
    rm -f "$sd16/rate-limits-acct16"
    ( cd "$SCRATCH" && _rl_json 33 1700007000 11 1700077000 \
        | XDG_RUNTIME_DIR="$st16" CC_STATUSLINE_RL_CACHE="" CC_STATUSLINE_RL_KEY="acct16" \
          bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "33%" || _has "$l2" "11%"; then
        _rl_fail "$name" "stdin shown for keyed session with no fetched line: $l2"
    elif [ -e "$sd16/rate-limits-acct16" ]; then
        _rl_fail "$name" "keyed cache seeded from stdin: $(cat "$sd16/rate-limits-acct16" 2>/dev/null)"
    else _rl_pass "$name"; fi
}

# ── ccswap account badge ────────────────────────────────────────────────────
# The badge names the ccswap slot the session's login matches (alias, else the
# short email name) and shows nothing whenever it cannot be sure.
_ccswap_json() {
    printf '{"model":{"display_name":"Model","id":"%s"},' "$1"
    printf '"cwd":"/home/test/ccswap","context_window":{"remaining_percentage":50,'
    printf '"context_window_size":1000000},"cost":{"total_duration_ms":300000},'
    printf '"session_id":"ccswap-test","rate_limits":{'
    printf '"five_hour":{"used_percentage":10,"resets_at":0},'
    printf '"seven_day":{"used_percentage":20,"resets_at":0}}}'
}
_ccswap_login() {  # path email org [account-uuid]
    printf '{"oauthAccount":{"accountUuid":"%s","emailAddress":"%s","organizationUuid":"%s"}}\n' \
        "${4:-11111111-2222-3333-4444-555555555555}" "$2" "$3" >"$1"
}
_ccswap_roster() {  # path [extra account entries, each prefixed with a comma]
    printf '{"activeAccountNumber":1,"sequence":[1,2,3,4,5,6,7,8],"accounts":{
        "1":{"email":"alice.anderson@acme.com","organizationUuid":"org-a","alias":null},
        "2":{"email":"bob@corp.io","organizationUuid":"org-b","alias":"work"},
        "3":{"email":"carol@corp.io","organizationUuid":"","alias":"ops.team@corp.io"},
        "4":{"email":"dave@else.com","organizationUuid":"org-d","alias":null}%s}}\n' "${2:-}" >"$1"
}

ccswap_badge_tests() {
    printf '\n'
    printf 'ccswap account badge tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local base="$SCRATCH/ccswap" out="$SCRATCH/ccswap.out" err="$SCRATCH/ccswap.err"
    local h root l2 name want deny model cols rc budget
    local -a fail_reasons
    rm -rf "$base"
    # Each case: setup shell code (run with $h and $root set) then a render
    # under the full render contract (exit 0, 2 lines, empty stderr, width);
    # `want` must appear on line 2 and `deny` must not. CCSWAP_WRAP=token runs
    # the statusline under a parent whose exec environment carries
    # CLAUDE_CODE_OAUTH_TOKEN while the statusline's own does not, the way
    # Claude Code consumes the variable.
    _ccswap_case() {  # name want deny model cols setup [env...]
        name="ccswap-$1"; want="$2"; deny="$3"; model="$4"; cols="$5"
        h="$base/$1/home"; root="$base/$1/roster"
        mkdir -p "$h/.claude" "$root"
        _ccswap_roster "$root/sequence.json"
        _ccswap_login "$h/.claude.json" alice.anderson@acme.com org-a
        (eval "$6") || { _rl_fail "$name" "setup failed"; return; }
        shift 6
        rc=0
        if [ "${CCSWAP_WRAP:-}" = token ]; then
            (cd "$SCRATCH" && _ccswap_json "$model" \
                | env CLAUDE_CODE_OAUTH_TOKEN="$CCSWAP_ANCESTOR_TOK" bash -c '"$@"; exit $?' _ \
                  env -u CLAUDE_CONFIG_DIR -u CLAUDE_CODE_OAUTH_TOKEN HOME="$h" \
                  STATUSLINE_CCSWAP=1 CC_STATUSLINE_CCSWAP_DIR="$root" CC_STATUSLINE_TOKEN_SCAN=1 \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/ccswap.rl" COLUMNS="$cols" STATUSLINE_WIDTH=200 \
                  "$@" bash "$STATUSLINE") >"$out" 2>"$err" || rc=$?
        else
            (cd "$SCRATCH" && _ccswap_json "$model" \
                | env -u CLAUDE_CONFIG_DIR -u CLAUDE_CODE_OAUTH_TOKEN HOME="$h" \
                  STATUSLINE_CCSWAP=1 CC_STATUSLINE_CCSWAP_DIR="$root" CC_STATUSLINE_TOKEN_SCAN=0 \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/ccswap.rl" COLUMNS="$cols" STATUSLINE_WIDTH=200 \
                  "$@" bash "$STATUSLINE") >"$out" 2>"$err" || rc=$?
        fi
        # The viewport narrows the budget to COLUMNS-1.
        budget=$((cols - 1 < 200 ? cols - 1 : 200))
        fail_reasons=()
        _render_contract "$out" "$err" "$rc" "$budget"
        l2=$(_rl_l2 "$out")
        if [ -n "$want" ] && ! _has "$l2" "$want"; then fail_reasons+=("missing '$want': $l2"); fi
        if [ -n "$deny" ] && _has "$l2" "$deny"; then fail_reasons+=("unexpected '$deny': $l2"); fi
        if [ ${#fail_reasons[@]} -eq 0 ]; then _rl_pass "$name"
        else _rl_fail "$name" "$(printf '%s; ' "${fail_reasons[@]}")"; fi
    }
    local c=claude-opus-4-6 A=alice.and
    local CCSWAP_ANCESTOR_TOK=sk-ant-oat01-ccswap-ancestor tokhash
    tokhash=$(printf '%s' "$CCSWAP_ANCESTOR_TOK" | cksum | cut -d' ' -f1)
    # Explicit-key runs: the key applies only without a cache path override, and
    # its cache lives in a scratch runtime dir with the fetcher off.
    local -a keyenv=(CC_STATUSLINE_RL_CACHE= XDG_RUNTIME_DIR="$SCRATCH/ccswap-rt" STATUSLINE_RL_FETCH=0)
    mkdir -p "$SCRATCH/ccswap-rt"
    _ccswap_case short-email "$A" 'alice.anderson' "$c" 200 ':'
    _ccswap_case alias work 'bob' "$c" 200 '_ccswap_login "$h/.claude.json" bob@corp.io org-b'
    _ccswap_case alias-email-short 'ops.tea' 'ops.team' "$c" 200 '_ccswap_login "$h/.claude.json" carol@corp.io ""'
    _ccswap_case no-dot-email dave 'dave@' "$c" 200 '_ccswap_login "$h/.claude.json" dave@else.com org-d'
    _ccswap_case alias-phone work '' "$c" 60 '_ccswap_login "$h/.claude.json" bob@corp.io org-b'
    # Multibyte names are cut by codepoint, never by byte.
    _ccswap_case multibyte-email 'ñño.ñár' 'ñño.ñárez' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"ñño.ñárez@x.com\",\"organizationUuid\":\"o\"}"
         _ccswap_login "$h/.claude.json" ñño.ñárez@x.com o'
    _ccswap_case multibyte-at-only 'ñññ' 'ñññ@' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"ñññ@x\",\"organizationUuid\":\"o\"}"
         _ccswap_login "$h/.claude.json" ñññ@x o'
    _ccswap_case long-multibyte-alias 'ééééééééééééééééééééééé…' 'éééééééééééééééééééééééé' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"e@x\",\"organizationUuid\":\"o\",\"alias\":\"éééééééééééééééééééééééééééééé\"}"
         _ccswap_login "$h/.claude.json" e@x o'
    # Fail closed.
    _ccswap_case org-mismatch '' "$A" "$c" 200 '_ccswap_login "$h/.claude.json" alice.anderson@acme.com org-other'
    _ccswap_case unknown-login '' 'eve' "$c" 200 '_ccswap_login "$h/.claude.json" eve@nowhere.com org-a'
    _ccswap_case no-login '' "$A" "$c" 200 'printf "{}\n" >"$h/.claude.json"'
    _ccswap_case no-roster '' "$A" "$c" 200 'rm -f "$root/sequence.json"'
    _ccswap_case bad-roster '' "$A" "$c" 200 'printf "not json\n" >"$root/sequence.json"'
    _ccswap_case concatenated-roster '' "$A" "$c" 200 \
        '_ccswap_roster "$root/sequence.json"; _ccswap_roster "$root/seq2"; cat "$root/seq2" >>"$root/sequence.json"'
    _ccswap_case concatenated-config '' "$A" "$c" 200 \
        '_ccswap_login "$h/.claude.json" alice.anderson@acme.com org-a; printf "{}\n" >>"$h/.claude.json"'
    _ccswap_case object-sequence '' "$A" "$c" 200 \
        'gsed_free=$(sed "s/\"sequence\":\[1,2,3,4,5,6,7,8\]/\"sequence\":{\"a\":1}/" "$root/sequence.json"); printf "%s\n" "$gsed_free" >"$root/sequence.json"'
    _ccswap_case numeric-email '' 'num5' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":5,\"organizationUuid\":\"o\",\"alias\":\"num5\"}"
         printf "%s\n" "{\"oauthAccount\":{\"emailAddress\":5,\"organizationUuid\":\"o\"}}" >"$h/.claude.json"'
    # Unsafe labels never reach printf %b, and never break the render.
    _ccswap_case backslash-n-alias '' 'ab' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"e@x\",\"organizationUuid\":\"o\",\"alias\":\"ab\\\\ndef\"}"
         _ccswap_login "$h/.claude.json" e@x o'
    _ccswap_case backslash-c-alias '' 'ab' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"e@x\",\"organizationUuid\":\"o\",\"alias\":\"ab\\\\cdef\"}"
         _ccswap_login "$h/.claude.json" e@x o'
    _ccswap_case nul-alias '' 'ab' "$c" 200 \
        '_ccswap_roster "$root/sequence.json" ",\"5\":{\"email\":\"e@x\",\"organizationUuid\":\"o\",\"alias\":\"ab\\u0000cd\"}"
         _ccswap_login "$h/.claude.json" e@x o'
    _ccswap_case gpt-model '' "$A" gpt-5.6-sol 200 ':' STATUSLINE_GPT_LIMITS=1 \
        CC_STATUSLINE_GPT_CACHE="$SCRATCH/ccswap.gpt" CC_STATUSLINE_GPT_FETCH=/usr/bin/true
    _ccswap_case disabled '' "$A" "$c" 200 ':' STATUSLINE_CCSWAP=0
    _ccswap_case token-session '' "$A" "$c" 200 ':' CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-ccswap
    # An ancestor-only token hides the badge even when the rate-limit scan is
    # skipped (explicit cache path, explicit key, or sharing off).
    CCSWAP_WRAP=token _ccswap_case ancestor-token-cache '' "$A" "$c" 200 ':'
    CCSWAP_WRAP=token _ccswap_case ancestor-token-key '' "$A" "$c" 200 ':' "${keyenv[@]}" CC_STATUSLINE_RL_KEY=label
    CCSWAP_WRAP=token _ccswap_case ancestor-token-empty-key '' "$A" "$c" 200 ':' "${keyenv[@]}" CC_STATUSLINE_RL_KEY=
    # A token session must not take the profile label mapped to the config's
    # login, even with the rate-limit scan skipped; its token-hash label wins.
    CCSWAP_WRAP=token _ccswap_case ancestor-token-profile-uuid '' 'MINE' "$c" 200 \
        'printf "%s\n" "{\"profiles\":{\"11111111-2222-3333-4444-555555555555\":{\"label\":\"MINE\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1
    CCSWAP_WRAP=token _ccswap_case ancestor-token-profile-hash TOKLBL 'MINE' "$c" 200 \
        'printf "%s\n" "{\"profiles\":{\"11111111-2222-3333-4444-555555555555\":{\"label\":\"MINE\"},\"'"$tokhash"'\":{\"label\":\"TOKLBL\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1 STATUSLINE_RL_SHARE=0
    # An explicit RL key still labels the badge.
    CCSWAP_WRAP=token _ccswap_case ancestor-token-profile-key KEYLBL 'MINE' "$c" 200 \
        'printf "%s\n" "{\"profiles\":{\"11111111-2222-3333-4444-555555555555\":{\"label\":\"MINE\"},\"label\":{\"label\":\"KEYLBL\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1 "${keyenv[@]}" CC_STATUSLINE_RL_KEY=label
    CCSWAP_WRAP=token _ccswap_case ancestor-token-share-off '' "$A" "$c" 200 ':' STATUSLINE_RL_SHARE=0
    # A `ccswap run` profile reads its own config home, not ~/.claude.json.
    _ccswap_case config-dir work "$A" "$c" 200 \
        'mkdir -p "$h/prof" && _ccswap_login "$h/prof/.claude.json" bob@corp.io org-b' \
        CLAUDE_CONFIG_DIR="$base/config-dir/home/prof"
    # A non-empty legacy <config home>/.config.json wins over ~/.claude.json.
    _ccswap_case legacy-config work "$A" "$c" 200 \
        '_ccswap_login "$h/.claude/.config.json" bob@corp.io org-b'
    # A real profile label wins; the unknown-id hint yields to a ccswap match.
    _ccswap_case profile-wins MINE "$A" "$c" 200 \
        'printf "%s\n" "{\"profiles\":{\"11111111-2222-3333-4444-555555555555\":{\"label\":\"MINE\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1
    _ccswap_case hint-yields "$A" '111111?' "$c" 200 \
        'printf "%s\n" "{\"profiles\":{}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1
    # Profile precedence follows the session's own config: the default login's
    # label must not win in a CLAUDE_CONFIG_DIR session on another account.
    _ccswap_case profile-other-uuid work 'AAA' "$c" 200 \
        'mkdir -p "$h/prof" && _ccswap_login "$h/prof/.claude.json" bob@corp.io org-b bbbbbbbb-0000-0000-0000-000000000000
         printf "%s\n" "{\"profiles\":{\"11111111-2222-3333-4444-555555555555\":{\"label\":\"AAA\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1 CLAUDE_CONFIG_DIR="$base/profile-other-uuid/home/prof"
    _ccswap_case profile-own-uuid BBB 'work' "$c" 200 \
        'mkdir -p "$h/prof" && _ccswap_login "$h/prof/.claude.json" bob@corp.io org-b bbbbbbbb-0000-0000-0000-000000000000
         printf "%s\n" "{\"profiles\":{\"bbbbbbbb-0000-0000-0000-000000000000\":{\"label\":\"BBB\"}}}" >"$h/.claude/profile-labels.json"' \
        STATUSLINE_PROFILE=1 CLAUDE_CONFIG_DIR="$base/profile-own-uuid/home/prof"
    unset -f _ccswap_case
}

# ── GPT/Codex integration tests ─────────────────────────────────────────────
_gpt_json() {
    printf '{"model":{"display_name":"GPT Test","id":"%s"},' "$1"
    printf '"cwd":"/home/test/gpt","context_window":{"remaining_percentage":50,'
    printf '"context_window_size":1000000},"cost":{"total_duration_ms":300000'
    [ -n "${2:-}" ] && printf ',"total_cost_usd":%s' "$2"
    printf '},"session_id":"gpt-test","rate_limits":{'
    printf '"five_hour":{"used_percentage":99,"resets_at":1700009660},'
    printf '"seven_day":{"used_percentage":98,"resets_at":1700361000}}}'
}

gpt_rate_limit_tests() {
    printf '\n'
    printf 'GPT/Codex integration tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local cache ccache out err l2 raw name id n csvc clsvc crcache crstate crdir crkey otherkey w fake hits phome token tokhash state statedir generic dedicated
    cache="$SCRATCH/gpt.cache"; ccache="$SCRATCH/gpt-claude.cache"
    out="$SCRATCH/gpt.out"; err="$SCRATCH/gpt.err"

    # All provider-explicit IDs route to the Codex cache. The fake 99%/98%
    # Claude payload must never leak into a GPT render.
    n=0
    for id in gpt-5.6-sol 'gpt-5.6-sol[1m]' claude-ocx-native--gpt-5.6-sol \
              clodex:openai-oauth:gpt-5.6-sol anthropic-openai-oauth__gpt-5.6-sol; do
        n=$((n + 1)); name="gpt-id-$n"
        printf '|||65|1700361000|604800|1699999990\n' >"$cache"; rm -f "$ccache"
        (cd "$SCRATCH" && _gpt_json "$id" \
            | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
              CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif ! _has "$l2" "7d" || ! _has "$l2" "65%"; then
            _rl_fail "$name" "weekly Codex limit missing for $id: $l2"
        elif _has "$l2" "5h" || _has "$l2" "99%" || _has "$l2" "98%"; then
            _rl_fail "$name" "Claude limits leaked for $id: $l2"
        elif [ -e "$ccache" ]; then _rl_fail "$name" "GPT render wrote Claude cache"
        else _rl_pass "$name"; fi
    done

    # A single 5h window is valid too.
    name="gpt-five-only"; printf '42|1700009660|18000||||1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "5h" || ! _has "$l2" "42%" || _has "$l2" "7d"; then
        _rl_fail "$name" "5h-only cache rendered incorrectly: $l2"
    else _rl_pass "$name"; fi

    # GPT pace uses each Codex window's reported duration. At the pinned clock,
    # 60% halfway through 5h is ahead, while 50% halfway through 7d is on pace.
    name="gpt-pace-ahead-and-on"
    printf '60|1700009000|18000|50|1700302400|604800|1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_PACE=arrow STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "60%↑" || ! _has "$l2" "50%→"; then
        _rl_fail "$name" "GPT pace projections wrong: $l2"
    else _rl_pass "$name"; fi

    name="gpt-pace-safe"
    printf '20|1700009000|18000|20|1700302400|604800|1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_PACE=arrow STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "↑" || _has "$l2" "→"; then _rl_fail "$name" "safe GPT pace showed an arrow: $l2"
    else _rl_pass "$name"; fi

    name="gpt-pace-zero-suppressed"
    printf '0|1700009000|18000|0|1700302400|604800|1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_PACE=arrow STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "↑" || _has "$l2" "→"; then _rl_fail "$name" "zero GPT window showed an arrow: $l2"
    else _rl_pass "$name"; fi

    # A 315-minute reported duration produces on-pace here; a hardcoded 300
    # minutes would incorrectly classify the same snapshot as ahead.
    name="gpt-pace-reported-duration"
    printf '85|1700004900|18900||||1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_PACE=arrow STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "85%→" || _has "$l2" "85%↑"; then
        _rl_fail "$name" "reported GPT duration was not used: $l2"
    else _rl_pass "$name"; fi

    name="gpt-pace-phone-width"
    printf '60|1700009000|18000|50|1700302400|604800|1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | env COLUMNS=46 STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
              CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); w=$(sed -n '2p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "60%↑" || ! _has "$l2" "50%→"; then
        _rl_fail "$name" "phone GPT pace detail missing: $l2"
    elif [ "$w" -gt 45 ]; then _rl_fail "$name" "phone GPT pace width $w exceeds 45"
    else _rl_pass "$name"; fi

    # Claude still requires weekly data. A five-hour-only Anthropic payload
    # remains hidden; weekly-only payloads are covered by the Claude tests.
    name="claude-partial-stays-hidden"
    printf '%s' '{"model":{"display_name":"Claude Opus 5","id":"claude-opus-5"},"cwd":"/home/test/rl","context_window":{"remaining_percentage":50,"context_window_size":1000000},"cost":{"total_duration_ms":300000},"session_id":"claude-partial","rate_limits":{"five_hour":{"used_percentage":42,"resets_at":1700009660}}}' >"$SCRATCH/claude-partial.json"
    (cd "$SCRATCH" && STATUSLINE_RL_SHARE=0 bash "$STATUSLINE" <"$SCRATCH/claude-partial.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "5h" || _has "$l2" "42%"; then
        _rl_fail "$name" "partial Claude payload became visible: $l2"
    else _rl_pass "$name"; fi

    # API-key routes are not ChatGPT plan accounts and must retain Claude input.
    name="gpt-api-key-excluded"; printf '|||65|1700361000|604800|1699999990\n' >"$cache"
    rm -f "$ccache"
    (cd "$SCRATCH" && _gpt_json clodex:openai:gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "99%" || ! _has "$l2" "98%" || _has "$l2" "65%"; then
        _rl_fail "$name" "API-key route used ChatGPT cache: $l2"
    else _rl_pass "$name"; fi

    # The feature is default-off even for an obvious gpt-* model.
    name="gpt-default-off"; rm -f "$ccache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | CC_STATUSLINE_GPT_CACHE="$cache" CC_STATUSLINE_RL_CACHE="$ccache" \
          bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "99%" || ! _has "$l2" "98%" || _has "$l2" "65%"; then
        _rl_fail "$name" "default-off toggle changed Claude limits: $l2"
    else _rl_pass "$name"; fi

    # Claude Code applies Claude prices to GPT tokens, so the resulting native
    # dollar value is invalid and hidden. Claude's own cost behavior is unchanged.
    name="gpt-native-cost-hidden"; printf '|||65|1700361000|604800|1699999990\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol 108.4706675 \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" '$108.47' || _has "$l2" '$'; then
        _rl_fail "$name" "invalid native GPT dollar cost was displayed: $l2"
    else _rl_pass "$name"; fi

    name="claude-native-cost-unchanged"; rm -f "$ccache"
    (cd "$SCRATCH" && _rl_json_rich \
        | CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" '$12.34'; then
        _rl_fail "$name" "Claude native cost disappeared: $l2"
    else _rl_pass "$name"; fi

    # A stale Codex snapshot blanks rates rather than falling back to Claude.
    name="gpt-stale-no-claude-fallback"; printf '|||65|1700361000|604800|1699999000\n' >"$cache"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "65%" || _has "$l2" "99%" || _has "$l2" "98%"; then
        _rl_fail "$name" "stale GPT cache fell back to wrong limits: $l2"
    else _rl_pass "$name"; fi

    # Agent-pane transcript correction changes the effective provider even when
    # stdin still reports the Claude parent model.
    name="gpt-transcript-effective-model"; printf '|||65|1700361000|604800|1699999990\n' >"$cache"
    rm -f "$ccache" "$ccache.fetching"
    printf '%s\n' '{"type":"assistant","message":{"model":"clodex:openai-oauth:gpt-5.6-sol","content":[]}}' >"$SCRATCH/gpt-transcript.jsonl"
    printf '%s' '{"model":{"display_name":"Claude Opus 5","id":"claude-opus-5"},"cwd":"/home/test/gpt","transcript_path":"' >"$SCRATCH/gpt-transcript.json"
    printf '%s' "$SCRATCH/gpt-transcript.jsonl" >>"$SCRATCH/gpt-transcript.json"
    printf '%s' '","context_window":{"remaining_percentage":50,"context_window_size":1000000},"cost":{"total_duration_ms":300000},"session_id":"gpt-pane","rate_limits":{"five_hour":{"used_percentage":99,"resets_at":1700009660},"seven_day":{"used_percentage":98,"resets_at":1700361000}}}' >>"$SCRATCH/gpt-transcript.json"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "65%" || _has "$l2" "99%" || _has "$l2" "98%"; then
        _rl_fail "$name" "transcript GPT model did not replace Claude limits: $l2"
    elif [ -e "$ccache" ] || [ -e "$ccache.fetching" ]; then
        _rl_fail "$name" "transcript-only GPT detection touched the Claude rate cache"
    else _rl_pass "$name"; fi

    # Colon is allowed only as another safe model-id character. The OAuth route
    # switches providers, while an API-key route remains excluded.
    name="gpt-transcript-api-key-excluded"
    printf '%s\n' '{"type":"assistant","message":{"model":"clodex:openai:gpt-5.6-sol","content":[]}}' >"$SCRATCH/gpt-api-key-transcript.jsonl"
    printf '%s' '{"model":{"display_name":"Claude Opus 5","id":"claude-opus-5"},"cwd":"/home/test/gpt","transcript_path":"' >"$SCRATCH/gpt-api-key-transcript.json"
    printf '%s' "$SCRATCH/gpt-api-key-transcript.jsonl" >>"$SCRATCH/gpt-api-key-transcript.json"
    printf '%s' '","context_window":{"remaining_percentage":50,"context_window_size":1000000},"cost":{"total_duration_ms":300000},"session_id":"gpt-api-key-pane","rate_limits":{"five_hour":{"used_percentage":99,"resets_at":1700009660},"seven_day":{"used_percentage":98,"resets_at":1700361000}}}' >>"$SCRATCH/gpt-api-key-transcript.json"
    rm -f "$ccache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-api-key-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "99%" || ! _has "$l2" "98%" || _has "$l2" "65%"; then
        _rl_fail "$name" "transcript API-key route used ChatGPT limits: $l2"
    else _rl_pass "$name"; fi

    # Claude profile labels must not identify a transcript-corrected Codex pane.
    # Detection must still avoid all Claude rate-limit work.
    name="gpt-token-profile-without-claude-fetch"
    phome="$SCRATCH/gpt-profile-home"; state="$SCRATCH/gpt-profile-state"
    mkdir -p "$phome/.claude" "$state"
    token="sk-ant-oat01-gpt-profile"; tokhash=$(printf '%s' "$token" | cksum | cut -d' ' -f1)
    printf '%s\n' '{"oauthAccount":{"accountUuid":"11111111-2222-3333-4444-555555555555"}}' >"$phome/.claude.json"
    printf '{"enabled":true,"profiles":{"%s":{"label":"GPTTOK","color":"blue"},"11111111-2222-3333-4444-555555555555":{"label":"CLAUDE","color":"red"}}}\n' "$tokhash" >"$phome/.claude/profile-labels.json"
    fake="$SCRATCH/fake-claude-usage-fetch.sh"; hits="$SCRATCH/gpt-profile-claude-fetch"
    printf '#!/usr/bin/env bash\nprintf x > "%s"\n' "$hits" >"$fake"; chmod +x "$fake"
    rm -f "$hits"
    statedir="$state/cc-statusline-$(id -u)"
    (cd "$SCRATCH" && env -u CC_STATUSLINE_RL_KEY HOME="$phome" XDG_RUNTIME_DIR="$state" STATUSLINE_PROFILE=1 \
        CLAUDE_CODE_OAUTH_TOKEN="$token" STATUSLINE_GPT_LIMITS=1 \
        CC_STATUSLINE_GPT_CACHE="$cache" CC_STATUSLINE_RL_CACHE="" \
        CC_STATUSLINE_RL_FETCH="$fake" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "GPTTOK" || _has "$l2" "CLAUDE"; then
        _rl_fail "$name" "Claude profile leaked into a Codex pane: $l2"
    elif ! _stays_absent "$hits" "$statedir/rate-limits-$tokhash" \
        "$statedir/rate-limits-$tokhash.fetching"; then
        _rl_fail "$name" "GPT profile resolution triggered Claude rate-limit work"
    else _rl_pass "$name"; fi

    # Profile suppression follows the effective Codex model, not the limits toggle.
    # Keep the actual Claude profile visible on wide and phone Claude renders.
    local profile_case profile_json profile_expected profile_limits profile_columns
    for profile_case in claude-wide claude-phone gpt-wide gpt-phone gpt-limits-off transcript-limits-off; do
        profile_limits=1; profile_columns=200; profile_expected=""
        case "$profile_case" in
            claude-wide) profile_json="$(_gpt_json claude-opus-4-6)"; profile_expected=CLAUDE ;;
            claude-phone) profile_json="$(_gpt_json claude-opus-4-6)"; profile_expected=CLAUDE; profile_columns=60 ;;
            gpt-wide) profile_json="$(_gpt_json gpt-5.6-sol)" ;;
            gpt-phone) profile_json="$(_gpt_json gpt-5.6-sol)"; profile_columns=60 ;;
            gpt-limits-off) profile_json="$(_gpt_json gpt-5.6-sol)"; profile_limits=0 ;;
            transcript-limits-off) profile_json="$(cat "$SCRATCH/gpt-transcript.json")"; profile_limits=0 ;;
        esac
        name="profile-$profile_case"
        (cd "$SCRATCH" && printf '%s' "$profile_json" \
            | env HOME="$phome" STATUSLINE_PROFILE=1 STATUSLINE_GPT_LIMITS="$profile_limits" \
              COLUMNS="$profile_columns" STATUSLINE_WIDTH=200 \
              CC_STATUSLINE_RL_CACHE="$ccache" CC_STATUSLINE_GPT_CACHE="$cache" \
              bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr"
        elif [ -n "$profile_expected" ] && ! _has "$l2" "$profile_expected"; then
            _rl_fail "$name" "Claude profile was lost: $l2"
        elif [ -z "$profile_expected" ] && { _has "$l2" "CLAUDE" || _has "$l2" "GPTTOK"; }; then
            _rl_fail "$name" "Claude profile shown for Codex: $l2"
        else _rl_pass "$name"; fi
    done

    # Fresh transcript-derived units render as a compact, rounded ChatGPT credit
    # estimate in the former dollar-cost position.
    crcache="$SCRATCH/gpt-credits.cache"
    printf 'ok|2074808840|1699999990\n' >"$crcache"
    name="gpt-credit-render"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); w=$(sed -n '2p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "2.07k cr" || _has "$l2" '$'; then
        _rl_fail "$name" "credit estimate rendered incorrectly: $l2"
    elif [ "$w" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ]; then
        _rl_fail "$name" "credit segment widened line 2 to $w columns"
    else _rl_pass "$name"; fi

    name="gpt-credit-below-1000"; printf 'ok|211289540|1699999990\n' >"$crcache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "211.29 cr"; then _rl_fail "$name" "sub-1000 credits rendered incorrectly: $l2"
    else _rl_pass "$name"; fi

    name="gpt-credit-zero-hidden"; printf 'ok|0|1699999990\n' >"$crcache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "0.00 cr" || _has "$l2" " cr"; then
        _rl_fail "$name" "fresh zero-usage session showed credits: $l2"
    else _rl_pass "$name"; fi

    # Official available balance is independent from the session estimate.
    # Isolated existing cache seam, pinned clock, all fetchers remain disabled.
    local balcase record expected model columns limits estimate_toggle
    : >"$SCRATCH/balance-transcript.jsonl"
    for balcase in combined live-precision zero tiny boundary credit-only stale future invalid negative exponent oversized absent phone disabled api claude estimate-off; do
        record="|||65|1700361000|604800|1699999990|1234.50"
        expected="1.23k cr"; model=gpt-5.6-sol; columns=200; limits=1; estimate_toggle=1
        case "$balcase" in
            live-precision) record="|||65|1700361000|604800|1699999990|54906.0662120000"; expected="54.91k cr" ;;
            tiny) record="|||65|1700361000|604800|1699999990|0.000000000000000001"; expected="<0.01 cr" ;;
            boundary) record="|||65|1700361000|604800|1699999990|999.995"; expected="1.00k cr" ;;
            zero) record="|||65|1700361000|604800|1699999990|0"; expected="0 cr" ;;
            credit-only) record="||||||1699999990|1234.50" ;;
            stale) record="|||65|1700361000|604800|1699999000|1234.50"; expected="" ;;
            future) record="|||65|1700361000|604800|1700000001|1234.50"; expected="" ;;
            invalid) record="|||65|1700361000|604800|1699999990|bad"; expected="" ;;
            negative) record="|||65|1700361000|604800|1699999990|-1"; expected="" ;;
            exponent) record="|||65|1700361000|604800|1699999990|1e3"; expected="" ;;
            oversized) record="|||65|1700361000|604800|1699999990|1234567890123456789"; expected="" ;;
            absent) record="|||65|1700361000|604800|1699999990"; expected="" ;;
            phone) columns=46; expected="" ;;
            disabled) limits=0; expected="" ;;
            api) model=clodex:openai:gpt-5.6-sol; expected="" ;;
            claude) model=claude-opus-4-6; expected="" ;;
            estimate-off) estimate_toggle=0 ;;
        esac
        printf '%s\n' "$record" >"$cache"
        printf 'ok|211289540|1699999990\n' >"$crcache"
        name="gpt-balance-$balcase"
        (cd "$SCRATCH" && _gpt_json "$model" \
            | jq --arg path "$SCRATCH/balance-transcript.jsonl" '. + {transcript_path: $path}' \
            | env COLUMNS="$columns" STATUSLINE_WIDTH=200 STATUSLINE_GPT_LIMITS="$limits" \
              STATUSLINE_GPT_CREDITS="$estimate_toggle" CC_STATUSLINE_GPT_CACHE="$cache" \
              CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
              bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out"); w=$(sed -n '2p' "$out" | vis_cols)
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr"
        elif [ "$(wc -l <"$out")" -ne 2 ]; then _rl_fail "$name" "expected two output lines"
        elif [ "$w" -gt "$((columns - 1))" ]; then _rl_fail "$name" "width overflow: $w"
        elif [ -n "$expected" ] && ! _has "$l2" "$expected"; then
            _rl_fail "$name" "missing $expected: $l2"
        elif [ -z "$expected" ] && _has "$l2" "1.23k cr"; then
            _rl_fail "$name" "unexpected balance: $l2"
        elif _has "$l2" "bal "; then
            _rl_fail "$name" "unexpected balance label: $l2"
        elif [ "$balcase" = combined ] && ! _has "$l2" "211.29 cr · 1.23k cr"; then
            _rl_fail "$name" "session estimate was lost: $l2"
        elif [ "$balcase" = estimate-off ] && _has "$l2" "211.29 cr"; then
            _rl_fail "$name" "estimate toggle was ignored: $l2"
        elif { [ "$balcase" = invalid ] || [ "$balcase" = zero ]; } && ! _has "$l2" "65%"; then
            _rl_fail "$name" "valid window was lost: $l2"
        else _rl_pass "$name"; fi
    done
    printf '|||65|1700361000|604800|1699999990\n' >"$cache"

    # Restore a positive cache for the width-tier checks below.
    printf 'ok|211289540|1699999990\n' >"$crcache"
    name="gpt-credit-phone-tier"
    (cd "$SCRATCH" && env COLUMNS=46 STATUSLINE_GPT_LIMITS=1 \
        CC_STATUSLINE_GPT_CACHE="$cache" CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); w=$(sed -n '2p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "phone tier kept credit segment: $l2"
    elif [ "$w" -gt 45 ]; then _rl_fail "$name" "phone credit render exceeded 45 columns: $w"
    else _rl_pass "$name"; fi

    name="gpt-credit-opt-out"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 STATUSLINE_GPT_CREDITS=0 \
        CC_STATUSLINE_GPT_CACHE="$cache" CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "STATUSLINE_GPT_CREDITS=0 still showed credits: $l2"
    else _rl_pass "$name"; fi

    name="gpt-credit-stale-hidden"; printf 'ok|2074808840|1699999000\n' >"$crcache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "stale credit cache stayed visible: $l2"
    else _rl_pass "$name"; fi

    name="gpt-credit-unavailable-hidden"; printf 'unavailable||1699999990\n' >"$crcache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "unavailable credit cache became visible: $l2"
    else _rl_pass "$name"; fi

    name="gpt-credit-malformed-cache-hidden"; printf 'ok|not-a-number|1699999990\n' >"$crcache"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_RL_CACHE="$ccache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "malformed credit cache became visible: $l2"
    else _rl_pass "$name"; fi

    # Full transcript scans are throttled to 60s. The fake helper also records
    # the pinned clock it receives from the statusline.
    fake="$SCRATCH/fake-credit-fetch.sh"
    cat >"$fake" <<'EOF'
#!/usr/bin/env bash
printf '%s' "${CC_STATUSLINE_NOW:-}" >"${CC_STATUSLINE_GPT_CREDITS_CACHE}.hit"
EOF
    chmod +x "$fake"
    name="gpt-credit-refresh-waits-60s"
    printf 'ok|211289540|1699999970\n' >"$crcache"
    rm -f "$crcache.hit" "$crcache.fetching"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_GPT_CREDITS_FETCH="$fake" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _stays_absent "$crcache.hit" "$crcache.fetching"; then
        _rl_fail "$name" "30-second cache triggered a full transcript scan"
    else _rl_pass "$name"; fi

    name="gpt-credit-refresh-at-60s"
    printf 'ok|211289540|1699999940\n' >"$crcache"
    rm -f "$crcache.hit" "$crcache.fetching"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$crcache" CC_STATUSLINE_GPT_CREDITS_FETCH="$fake" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _wait_for_content "$crcache.hit" "1700000000"; then
        _rl_fail "$name" "60-second refresh did not run with pinned clock"
    elif [ ! -e "$crcache.fetching" ]; then _rl_fail "$name" "credit refresh marker missing"
    else _rl_pass "$name"; fi

    # Codex usage snapshots receive the same pinned clock as transcript credits.
    fake="$SCRATCH/fake-codex-usage-fetch.sh"
    cat >"$fake" <<'EOF'
#!/usr/bin/env bash
printf '%s' "${CC_STATUSLINE_NOW:-}" >"${CC_STATUSLINE_GPT_CACHE}.now"
EOF
    chmod +x "$fake"
    name="gpt-limit-fetch-receives-clock"
    rm -f "$cache" "$cache.fetching" "$cache.now"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_GPT_FETCH="$fake" CC_STATUSLINE_RL_CACHE="$ccache" \
          bash "$STATUSLINE") >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _wait_for_content "$cache.now" "1700000000"; then
        _rl_fail "$name" "Codex usage helper did not receive pinned clock"
    else _rl_pass "$name"; fi
    printf '|||65|1700361000|604800|1699999990\n' >"$cache"

    # A cache keyed for another transcript must never appear in this session.
    name="gpt-credit-session-isolation"; crstate="$SCRATCH/gpt-credit-state"
    crdir="$crstate/cc-statusline-$(id -u)"; mkdir -p "$crdir"
    otherkey=$(printf '%s' "$SCRATCH/other-session.jsonl" | cksum | cut -d' ' -f1)
    printf 'ok|999999999|1699999990\n' >"$crdir/gpt-credits-$otherkey"
    crkey=$(printf '%s' "$SCRATCH/gpt-transcript.jsonl" | cksum | cut -d' ' -f1)
    rm -f "$crdir/gpt-credits-$crkey"
    (cd "$SCRATCH" && STATUSLINE_GPT_LIMITS=1 XDG_RUNTIME_DIR="$crstate" \
        CC_STATUSLINE_GPT_CACHE="$cache" CC_STATUSLINE_GPT_CREDITS_CACHE="" \
        CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" " cr"; then _rl_fail "$name" "another session's credits leaked: $l2"
    else _rl_pass "$name"; fi

    # Weekly-only also survives the phone tier and keeps the context fallback
    # from replacing a real rate window.
    name="gpt-phone-weekly-only"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | env COLUMNS=46 STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
              CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "7d" || ! _has "$l2" "65%" || _has "$l2" "5h"; then
        _rl_fail "$name" "phone weekly-only limit rendered incorrectly: $l2"
    else _rl_pass "$name"; fi

    # GPT selects only its dedicated Codex component cache and OpenAI link, even
    # when the Claude cache contains a conflicting status.
    csvc="$SCRATCH/gpt-codex-svc"; clsvc="$SCRATCH/gpt-claude-svc"
    printf '|||65|1700361000|604800|1699999990\n' >"$cache"
    printf 'operational\n' >"$csvc"; printf 'incident:Claude outage\n' >"$clsvc"
    name="gpt-service-source-and-link"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_SVC_CACHE="$clsvc" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); raw=$(sed -n '2p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "✓" || _has "$l2" "⚠"; then
        _rl_fail "$name" "GPT selected Claude status: $l2"
    elif ! _has "$raw" "https://status.openai.com/" || _has "$raw" "https://status.claude.com"; then
        _rl_fail "$name" "GPT service hyperlink selected the wrong provider"
    elif [ "$(head -1 "$csvc")" != operational ] || [ "$(head -1 "$clsvc")" != "incident:Claude outage" ]; then
        _rl_fail "$name" "provider service caches were cross-written"
    else _rl_pass "$name"; fi

    name="gpt-service-degraded"
    printf 'degraded_performance:Codex API:Codex API\n' >"$csvc"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_SVC_CACHE="$clsvc" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "~" || _has "$l2" "⚠"; then
        _rl_fail "$name" "Codex degraded status rendered incorrectly: $l2"
    else _rl_pass "$name"; fi

    # A missing Codex cache must not fall back to the available Claude cache.
    name="gpt-service-missing-no-claude-fallback"; rm -f "$csvc"
    printf 'operational\n' >"$clsvc"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_SVC_CACHE="$clsvc" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); raw=$(sed -n '2p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "✓" || _has "$raw" "status.claude.com"; then
        _rl_fail "$name" "missing Codex status fell back to Claude: $l2"
    else _rl_pass "$name"; fi

    # With no dedicated override, GPT status inherits the generic service
    # fetcher override. A dedicated override still has first precedence.
    generic="$SCRATCH/fake-generic-svc.sh"; dedicated="$SCRATCH/fake-codex-svc.sh"
    hits="$SCRATCH/gpt-svc-fetch-hit"
    cat >"$generic" <<'EOF'
#!/usr/bin/env bash
printf 'generic|%s|%s' "${CC_STATUSLINE_SVC_COMPONENT:-}" "${CC_STATUSLINE_SVC_URL:-}" >"$TEST_HIT"
EOF
    cat >"$dedicated" <<'EOF'
#!/usr/bin/env bash
printf 'dedicated|%s|%s' "${CC_STATUSLINE_SVC_COMPONENT:-}" "${CC_STATUSLINE_SVC_URL:-}" >"$TEST_HIT"
EOF
    chmod +x "$generic" "$dedicated"

    name="gpt-service-generic-fetch-fallback"; rm -f "$csvc" "$hits"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | TEST_HIT="$hits" STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_CODEX_SVC_FETCH="" \
          CC_STATUSLINE_SVC_FETCH="$generic" CC_STATUSLINE_RL_CACHE="$ccache" \
          bash "$STATUSLINE") >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _wait_for_content "$hits" "generic|Codex API|https://status.openai.com/api/v2/components.json"; then
        _rl_fail "$name" "generic service override was not used for GPT"
    else _rl_pass "$name"; fi

    name="gpt-service-dedicated-fetch-precedence"; rm -f "$csvc" "$hits"
    (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
        | TEST_HIT="$hits" STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$cache" \
          CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_CODEX_SVC_FETCH="$dedicated" \
          CC_STATUSLINE_SVC_FETCH="$generic" CC_STATUSLINE_RL_CACHE="$ccache" \
          bash "$STATUSLINE") >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _wait_for_content "$hits" "dedicated|Codex API|https://status.openai.com/api/v2/components.json"; then
        _rl_fail "$name" "dedicated Codex service override did not win"
    else _rl_pass "$name"; fi

    # Claude sessions still ignore the Codex cache and link.
    name="claude-service-source-unchanged"; printf 'major_outage:Codex API:Codex API\n' >"$csvc"
    printf 'operational\n' >"$clsvc"
    (cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | CC_STATUSLINE_CODEX_SVC_CACHE="$csvc" CC_STATUSLINE_SVC_CACHE="$clsvc" \
          CC_STATUSLINE_RL_CACHE="$ccache" bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); raw=$(sed -n '2p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "✓" || _has "$l2" "✗"; then
        _rl_fail "$name" "Claude selected Codex status: $l2"
    elif ! _has "$raw" "https://status.claude.com" || _has "$raw" "status.openai.com"; then
        _rl_fail "$name" "Claude service hyperlink changed provider"
    else _rl_pass "$name"; fi
}

# ── Proxied-model tests (GLM through claudish/LiteLLM) ─────────────────────
proxied_model_tests() {
    printf '\n'
    printf 'proxied-model tests\n'
    printf '%s\n' "------------------------------------------------------------"
    local out="$SCRATCH/px-out" err="$SCRATCH/px-err" svc="$SCRATCH/px-svc" rl="$SCRATCH/px-rl"
    local tok="$SCRATCH/px-tokens.json" hit="$SCRATCH/px-hit" fetch="$SCRATCH/px-fetch.sh"
    local tr="$SCRATCH/px-tr.jsonl" name l2 id w free bare
    printf 'operational\n' >"$svc"
    # Authoritative Claude limits that must never surface on a proxied model.
    printf '41|1700009000|42|1700361000|1699999990\n' >"$rl"
    printf '#!/usr/bin/env bash\nprintf hit >>"%s"\n' "$hit" >"$fetch"; chmod +x "$fetch"
    printf '{"input_tokens":68719,"total_cost":0.254,"context_window":"unknown","provider_name":"LiteLLM","is_estimated":true}' >"$tok"

    _px_json() {  # _px_json <model-id> [transcript]
        printf '{"model":{"display_name":"%s","id":"%s"},"cwd":"/home/test/px","session_id":"px",' "$1" "$1"
        printf '"transcript_path":"%s","context_window":{"remaining_percentage":93,"context_window_size":1000000,' "${2:-}"
        printf '"current_usage":{"input_tokens":1903,"cache_creation_input_tokens":0,"cache_read_input_tokens":66816}},'
        printf '"cost":{"total_duration_ms":300000,"total_cost_usd":1.23},'
        printf '"prompt_cache":{"caching_observed":true,"warm":true,"ttl":"1h","expires_at":1700002520},'
        printf '"rate_limits":{"five_hour":{"used_percentage":31,"resets_at":1700009000},"seven_day":{"used_percentage":32,"resets_at":1700361000}}}'
    }
    _px_run() {  # _px_run <model-id> [transcript]; extra env comes from the caller
        rm -f "$hit"
        (cd "$SCRATCH" && _px_json "$@" | CC_STATUSLINE_SVC_CACHE="$svc" CC_STATUSLINE_RL_CACHE="$rl" \
            bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
    }

    # Prefixed, bare and non-GLM ids: bare name, context kept, no Claude data.
    for id in litellm@glm-5.3-flash-max glm-5.3-flash-max openrouter@z-ai/glm-5.3 litellm@kimi-k3 'litellm@glm-5.3-flash-max[1m]' openrouter@gpt-6.1-sol litellm@glm-5.3-claude-distill glm-5.3-claude-distill; do
        name="proxied-no-claude-data-${id//\//_}"
        _px_run "$id"
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif bare=${id#*@}; ! _has "$l2" " ${bare%%\[*} " || _has "$l2" "@"; then _rl_fail "$name" "model name: $l2"
        elif ! _has "$l2" "7%" || ! _has "$l2" "69k/1M"; then _rl_fail "$name" "context lost: $l2"
        elif _has "$l2" "5h" || _has "$l2" "7d" || _has "$l2" '$' || _has "$l2" "✓" || _has "$l2" "42m"; then
            _rl_fail "$name" "Claude data on a proxied model: $l2"
        else _rl_pass "$name"; fi
    done

    # Stale caches and a mapped badge: Claude spawns both fetchers and shows
    # the badge (the control), a proxied model does neither.
    local home="$SCRATCH/px-home" stale="$SCRATCH/px-stale"
    mkdir -p "$home/.claude"; _ccswap_login "$home/.claude.json" a@b.c org
    printf '{"profiles":{"11111111-2222-3333-4444-555555555555":{"label":"MINE"}}}\n' >"$home/.claude/profile-labels.json"
    printf '#!/usr/bin/env bash\nprintf hit >"$CC_STATUSLINE_%s.hit"\n' SVC_CACHE >"$fetch"
    printf '#!/usr/bin/env bash\nprintf hit >"$CC_STATUSLINE_%s.hit"\n' RL_CACHE >"$fetch.rl"; chmod +x "$fetch" "$fetch.rl"
    for id in claude-opus-5 litellm@glm-5.3-flash-max openrouter@gpt-6.1-sol; do
        name="proxied-fetch-and-badge-$id"
        rm -f "$stale".*
        (cd "$SCRATCH" && _px_json "$id" | HOME="$home" STATUSLINE_PROFILE=1 \
            CC_STATUSLINE_SVC_CACHE="$stale.svc" CC_STATUSLINE_RL_CACHE="$stale.rl" \
            CC_STATUSLINE_SVC_FETCH="$fetch" CC_STATUSLINE_RL_FETCH="$fetch.rl" \
            bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
        if [ "$id" = claude-opus-5 ]; then
            if ! _wait_for_content "$stale.svc.hit" hit || ! _wait_for_content "$stale.rl.hit" hit || ! _has "$l2" MINE; then
                _rl_fail "$name" "control did not fetch or badge: $l2"
            else _rl_pass "$name"; fi
        else
            sleep 0.5   # the fetchers would run in the background
            if [ -e "$stale.svc.hit" ] || [ -e "$stale.rl.hit" ] || [ -e "$stale.rl.fetching" ] || _has "$l2" MINE; then
                _rl_fail "$name" "Claude fetch or badge on a proxied model: $l2"
            else _rl_pass "$name"; fi
        fi
    done

    # The transport survives a transcript that names the bare GPT id: no Codex
    # limits, which a bare GPT session (the control) does show.
    local gcache="$SCRATCH/px-gpt"
    printf '|||65|1700361000|604800|1699999990\n' >"$gcache"
    printf '{"type":"assistant","message":{"model":"gpt-6.1-sol"}}\n' >"$tr"
    for id in gpt-6.1-sol openrouter@gpt-6.1-sol; do
        name="proxied-gpt-codex-limits-$id"
        STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$gcache" _px_run "$id" "$tr"
        w=0; _has "$l2" "65%" && w=1
        if [ "$w" = "$([ "$id" = gpt-6.1-sol ] && echo 1 || echo 0)" ] && ! _has "$l2" '$'; then _rl_pass "$name"
        else _rl_fail "$name" "$l2"; fi
    done

    # A held context percentage belongs to one transport: switching the session
    # to a prefixed id must not re-show the bare id's snapshot.
    local z='"current_usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0},"total_input_tokens":0,"total_output_tokens":0,"used_percentage":0,"remaining_percentage":100,"context_window_size":1000000'
    printf '{"type":"assistant","message":{"model":"gpt-6.1-sol","usage":{"input_tokens":1903,"cache_creation_input_tokens":0,"cache_read_input_tokens":66816,"output_tokens":5}}}\n' >"$tr"
    for id in gpt-6.1-sol openrouter@gpt-6.1-sol; do
        name="proxied-context-hold-$id"
        rm -f "$SCRATCH/px-snap"
        CC_STATUSLINE_CTX_CACHE="$SCRATCH/px-snap" _px_run gpt-6.1-sol "$tr"
        (cd "$SCRATCH" && printf '{"model":{"display_name":"%s","id":"%s"},"cwd":"/home/test/px","session_id":"px","transcript_path":"%s","context_window":{%s}}' "$id" "$id" "$tr" "$z" \
            | STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_CACHE="$SCRATCH/px-snap" bash "$STATUSLINE") >"$out" 2>"$err"
        w=$(jq -r .source "$CC_STATUSLINE_CTX_EXPORT_DIR/px.json" 2>&1)
        if [ "$id" = gpt-6.1-sol ] && [ "$w" = held ]; then _rl_pass "$name"
        elif [ "$id" != gpt-6.1-sol ] && [ "$w" != held ]; then _rl_pass "$name"
        else _rl_fail "$name" "source $w"; fi
    done

    # The export keeps the stdin id and the bare effective one.
    name="proxied-export-ids"
    STATUSLINE_CTX_EXPORT=1 _px_run litellm@glm-5.3-flash-max
    if jq -e '.model_id == "litellm@glm-5.3-flash-max" and .effective_model_id == "glm-5.3-flash-max"' \
        "$CC_STATUSLINE_CTX_EXPORT_DIR/px.json" >/dev/null 2>&1; then _rl_pass "$name"
    else _rl_fail "$name" "$(cat "$CC_STATUSLINE_CTX_EXPORT_DIR/px.json" 2>&1)"; fi

    # A GLM subagent reports its Claude parent on stdin; the reverse is Claude.
    for id in glm-5.3-flash-max z-ai/glm-5.3; do
        name="proxied-glm-subagent-transcript-${id//\//_}"
        printf '{"type":"assistant","message":{"model":"%s"}}\n' "$id" >"$tr"
        _px_run claude-opus-5 "$tr"
        if ! _has "$l2" "$id" || _has "$l2" "7d" || _has "$l2" '$'; then _rl_fail "$name" "$l2"
        else _rl_pass "$name"; fi
    done
    name="proxied-claude-transcript-stays-claude"
    printf '{"type":"assistant","message":{"model":"claude-opus-5"}}\n' >"$tr"
    _px_run litellm@glm-5.3-flash-max "$tr"
    if ! _has "$l2" "Opus 5" || ! _has "$l2" "7d" || ! _has "$l2" '$1.23'; then _rl_fail "$name" "$l2"
    else _rl_pass "$name"; fi

    # Vertex and Bedrock Claude ids stay Claude.
    for id in claude-haiku-4-5@20251001 us.anthropic.claude-opus-5-v1:0 anthropic/claude-opus-5; do
        name="proxied-claude-id-kept-$id"
        _px_run "$id"
        if ! _has "$l2" "$id" || ! _has "$l2" "7d"; then _rl_fail "$name" "$l2"; else _rl_pass "$name"; fi
    done

    # claudish appends its own segment to line 2: leave room for the real text.
    local suffix=" • LiteLLM • ~\$0.254 • 68k tokens"
    for id in litellm@glm-5.3-flash-max claude-opus-5; do
        for w in 110 130; do
            name="claudish-suffix-fits-$id-$w"
            CLAUDISH_TOKEN_FILE="$tok" STATUSLINE_WIDTH=$w _px_run "$id"
            free=$((w - $(sed -n '2p' "$out" | vis_cols)))
            if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
            elif [ "$free" -lt "$(printf '%s' "$suffix" | vis_cols)" ]; then _rl_fail "$name" "only $free columns left: $l2"
            else _rl_pass "$name"; fi
        done
    done
    # So do narrower panes, across the switch from the wide to the phone layout.
    for w in 70 80 90 $(seq 94 109); do
        name="claudish-suffix-fits-phone-$w"
        CLAUDISH_TOKEN_FILE="$tok" COLUMNS=$w STATUSLINE_WIDTH=130 _px_run claude-opus-5
        free=$((w - $(sed -n '2p' "$out" | vis_cols)))
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$free" -lt "$(printf '%s' "$suffix" | vis_cols)" ]; then _rl_fail "$name" "only $free columns left: $l2"
        else _rl_pass "$name"; fi
    done
    # A malformed or missing token file reserves nothing and stays silent.
    _px_run claude-opus-5; local plain="$l2"
    for id in malformed missing; do
        name="claudish-token-file-$id"
        printf 'not json' >"$tok"; [ "$id" = missing ] && rm -f "$tok"
        CLAUDISH_TOKEN_FILE="$tok" _px_run claude-opus-5
        if [ -s "$err" ] || [ "$l2" != "$plain" ]; then _rl_fail "$name" "$(head -1 "$err") $l2"
        else _rl_pass "$name"; fi
    done
}

# ── Update-indicator tests ─────────────────────────────────────────────────
# The line-1 right-aligned "⇡ X.Y.Z" (STATUSLINE_UPDATE_CHECK, default on).
# Seeds the cache through the CC_STATUSLINE_UPDATE_CACHE seam and asserts when
# the indicator shows (only a strictly newer tag), that it never breaks the
# width budget (dropped, not truncated, when line 1 has no room), that it is
# hyperlinked to the release page, and that a malformed cache line can never
# reach the terminal.
update_check_tests() {
    printf '\n'
    printf 'update-indicator tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local name out err l1 raw1 w1 w2 cache local_ver bad
    local_ver=$(head -1 "$REPO_DIR/VERSION" 2>/dev/null)
    cache="$SCRATCH/upd-seam-cache"

    _upd_run() {  # _upd_run <out> <err> <env...> -- render 18-session-name
        local o="$1" e="$2"; shift 2
        ( cd "$SCRATCH" && env "$@" CC_STATUSLINE_RL_CACHE="$SCRATCH/upd.cache" \
            bash "$STATUSLINE" <"$FIXTURES/18-session-name.json" ) >"$o" 2>"$e"
    }
    _upd_l1() { sed -n '1p' "$1" | _strip_ansi; }
    _w() { sed -n "$2p" "$1" | vis_cols; }

    # 1. Newer tag -> gold "⇡ 99.0.0" on line 1, both lines the same width and
    #    inside the budget, and the raw line carries the OSC 8 release link.
    name="upd-newer-shows"; out="$SCRATCH/upd1.out"; err="$SCRATCH/upd1.err"
    printf 'v99.0.0\n' > "$cache"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out"); raw1=$(sed -n '1p' "$out"); w1=$(_w "$out" 1); w2=$(_w "$out" 2)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "⇡ 99.0.0"; then _rl_fail "$name" "line 1 missing '⇡ 99.0.0': $l1"
    elif [ "$w1" -ne "$w2" ]; then _rl_fail "$name" "line widths differ after placement: $w1 vs $w2"
    elif [ "$w1" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ]; then _rl_fail "$name" "line 1 width $w1 exceeds budget"
    elif ! _has "$raw1" "releases/tag/v99.0.0"; then _rl_fail "$name" "release hyperlink missing from raw line 1"
    else _rl_pass "$name"; fi

    # 2. Right-aligned: the indicator is the LAST visible text on line 1 (one
    #    trailing space, then the top-right corner glyph U+E0B8; no padding run
    #    after it).
    name="upd-right-aligned"
    case "$l1" in
        *"⇡ 99.0.0 "$'\xee\x82\xb8') _rl_pass "$name" ;;
        *) _rl_fail "$name" "indicator not at the right edge: [$l1]" ;;
    esac

    # 3. Same version as the installed VERSION file -> hidden.
    name="upd-same-hidden"; out="$SCRATCH/upd3.out"; err="$SCRATCH/upd3.err"
    printf 'v%s\n' "$local_ver" > "$cache"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "⇡"; then _rl_fail "$name" "indicator shown for the installed version $local_ver: $l1"
    else _rl_pass "$name"; fi

    # 4. Older tag (a rollback, or a stale cache after a local upgrade) -> hidden.
    name="upd-older-hidden"; out="$SCRATCH/upd4.out"; err="$SCRATCH/upd4.err"
    printf 'v0.0.1\n' > "$cache"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "⇡"; then _rl_fail "$name" "indicator shown for an older tag: $l1"
    else _rl_pass "$name"; fi

    # 5. Numeric, not lexical: MAJOR.1000.0 beats MAJOR.9.x even though "1" sorts
    #    before "9" as text; a bare tag without the "v" is accepted too.
    name="upd-numeric-compare"; out="$SCRATCH/upd5.out"; err="$SCRATCH/upd5.err"
    printf '%s\n' "${local_ver%%.*}.1000.0" > "$cache"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "⇡ ${local_ver%%.*}.1000.0"; then _rl_fail "$name" "minor 1000 not treated as newer: $l1"
    else _rl_pass "$name"; fi

    # 6. Malformed cache lines (escape injection, shell text, pre-release
    #    suffix, junk) never render, and none of their bytes reach line 1.
    #    The first entry embeds a real ESC and BEL (an OSC 8 open sequence).
    for bad in "v1.2.3$(printf '\033')]8;;https://evil$(printf '\a')" 'v1.2.3-rc1' \
               'v99.0.0; rm -rf /' '99' 'latest' 'v99.0.0 extra'; do
        name="upd-bad-cache-hidden"; out="$SCRATCH/upd6.out"; err="$SCRATCH/upd6.err"
        printf '%s\n' "$bad" > "$cache"
        _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$cache"
        l1=$(_upd_l1 "$out"); raw1=$(sed -n '1p' "$out")
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr for [${bad//[^[:print:]]/?}]: $(head -1 "$err")"
        elif _has "$l1" "⇡"; then _rl_fail "$name" "indicator shown for malformed [${bad//[^[:print:]]/?}]: $l1"
        elif _has "$raw1" "evil" || _has "$raw1" "rm -rf"; then _rl_fail "$name" "cache bytes leaked into line 1 for [${bad//[^[:print:]]/?}]"
        else _rl_pass "$name [${bad//[^[:print:]]/?}]"; fi
    done

    # 7. Opt-OUT: STATUSLINE_UPDATE_CHECK=0 hides it even with a newer tag.
    name="upd-opt-out"; out="$SCRATCH/upd7.out"; err="$SCRATCH/upd7.err"
    printf 'v99.0.0\n' > "$cache"
    _upd_run "$out" "$err" STATUSLINE_UPDATE_CHECK=0 CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "⇡"; then _rl_fail "$name" "indicator shown while opted out (=0): $l1"
    else _rl_pass "$name"; fi

    # 8. STATUSLINE_HYPERLINKS=0 keeps the text but drops the OSC 8 wrapper.
    name="upd-hyperlinks-off"; out="$SCRATCH/upd8.out"; err="$SCRATCH/upd8.err"
    _upd_run "$out" "$err" STATUSLINE_HYPERLINKS=0 CC_STATUSLINE_UPDATE_CACHE="$cache"
    l1=$(_upd_l1 "$out"); raw1=$(sed -n '1p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "⇡ 99.0.0"; then _rl_fail "$name" "indicator missing with hyperlinks off: $l1"
    elif _has "$raw1" "releases/tag"; then _rl_fail "$name" "OSC 8 link emitted with STATUSLINE_HYPERLINKS=0"
    else _rl_pass "$name"; fi

    # 9. No room: a line 1 that already fills the budget (long title + long dir
    #    trimmed to TARGET) DROPS the indicator instead of overflowing.
    name="upd-no-room-dropped"; out="$SCRATCH/upd9.out"; err="$SCRATCH/upd9.err"
    local longdir="$SCRATCH/upd-long/aaaaaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbbbbb/ccccccccccccccccccccccccc"
    mkdir -p "$longdir"
    { printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},"cwd":"%s",' "$longdir"
      printf '"session_name":"a very long descriptive session title that fills",'
      printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000},'
      printf '"cost":{"total_duration_ms":300000},"session_id":"upd9"}'; } \
      | ( cd "$SCRATCH" && env CC_STATUSLINE_UPDATE_CACHE="$cache" \
            CC_STATUSLINE_RL_CACHE="$SCRATCH/upd9.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l1=$(_upd_l1 "$out"); w1=$(_w "$out" 1); w2=$(_w "$out" 2)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$w1" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ] || [ "$w2" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ]; then
        _rl_fail "$name" "widths $w1/$w2 exceed budget with the indicator: $l1"
    elif [ "$w1" -ne "$w2" ]; then _rl_fail "$name" "line widths differ: $w1 vs $w2"
    elif _has "$l1" "⇡" && [ "$w1" -gt "$((SAFE_WIDTH - 3))" ]; then
        _rl_fail "$name" "indicator kept past TARGET: $l1"
    else _rl_pass "$name"; fi

    # 10. Default cache path: with the seam blank, the state dir's update-check
    #     file (via XDG_RUNTIME_DIR) is read, exactly where the fetcher writes.
    name="upd-default-path"; out="$SCRATCH/upd10.out"; err="$SCRATCH/upd10.err"
    local statedir; statedir="$SCRATCH/upd-state/cc-statusline-$(id -u)"
    mkdir -p "$statedir"; printf 'v99.0.0\n' > "$statedir/update-check"
    _upd_run "$out" "$err" XDG_RUNTIME_DIR="$SCRATCH/upd-state" CC_STATUSLINE_UPDATE_CACHE=""
    l1=$(_upd_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "⇡ 99.0.0"; then _rl_fail "$name" "default state-dir cache not read: $l1"
    else _rl_pass "$name"; fi

    # 11. Spawn throttle: an executable fake fetcher is spawned once when the
    #     cache is stale, and NOT again while the .fetching marker is fresh.
    name="upd-spawn-throttle"; out="$SCRATCH/upd11.out"; err="$SCRATCH/upd11.err"
    local fake="$SCRATCH/fake-update-fetch.sh" hits="$SCRATCH/upd11.hits" c11="$SCRATCH/upd11.cache"
    printf '#!/usr/bin/env bash\nprintf x >> "%s"\n' "$hits" > "$fake"; chmod +x "$fake"
    rm -f "$hits" "$c11" "$c11.fetching"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$c11" CC_STATUSLINE_UPDATE_FETCH="$fake"
    _upd_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$c11" CC_STATUSLINE_UPDATE_FETCH="$fake"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ ! -f "$c11.fetching" ]; then _rl_fail "$name" ".fetching marker not written"
    elif ! _wait_for_content "$hits" "x" || ! _stays_content "$hits" "x"; then
        _rl_fail "$name" "expected exactly 1 spawn across 2 renders, got $(wc -c <"$hits" 2>/dev/null | tr -d ' ')"
    else _rl_pass "$name"; fi

    # 12. Phone layout: same placement rule; a narrow viewport never overflows.
    name="upd-phone-width"; out="$SCRATCH/upd12.out"; err="$SCRATCH/upd12.err"
    printf 'v99.0.0\n' > "$cache"
    _upd_run "$out" "$err" COLUMNS=46 CC_STATUSLINE_UPDATE_CACHE="$cache"
    w1=$(_w "$out" 1); w2=$(_w "$out" 2)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$w1" -gt 45 ] || [ "$w2" -gt 45 ]; then _rl_fail "$name" "widths $w1/$w2 exceed COLUMNS-1 (45)"
    elif [ "$w1" -ne "$w2" ]; then _rl_fail "$name" "line widths differ: $w1 vs $w2"
    else _rl_pass "$name"; fi
}

# ── Phone-layout tests ─────────────────────────────────────────────────────
# Cover the viewport-driven layout switch: COLUMNS narrows SAFE_WIDTH, a width
# under STATUSLINE_PHONE_COLS selects the phone render (folder + branch on line
# 1, account + 5h/7d on line 2), and STATUSLINE_LAYOUT forces a tier either way.
# Pace marker (STATUSLINE_PACE) and growing rate bars (STATUSLINE_BAR_WIDTH).
# Clock: the 5h window is 10% elapsed, the 7d window 78.6% (day 6 of 7).
pace_marker_tests() {
    printf '\npace marker tests\n'
    local out="$SCRATCH/pm.out" err="$SCRATCH/pm.err" l2 raw name want w small width
    local five=1700016200 seven=1700129600
    _pm() {  # five_reset seven_reset [env...]
        local f="$1" s="$2"; shift 2
        (cd "$SCRATCH" && _rl_json 50 "$f" 26 "$s" | env STATUSLINE_THEME=classic STATUSLINE_WIDTH=300 \
            STATUSLINE_RL_SHARE=0 "$@" bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out"); [ -s "$err" ] && l2="STDERR $(head -1 "$err")"
    }
    _pm_want() {  # name substring...
        name="$1"; shift
        for want in "$@"; do
            _has "$l2" "$want" || { _rl_fail "$name" "missing '$want': $l2"; return; }
        done
        _rl_pass "$name"
    }
    _pm_lacks() {  # name substring...
        name="$1"; shift
        for want in STDERR "$@"; do
            if _has "$l2" "$want"; then _rl_fail "$name" "unexpected '$want': $l2"; return; fi
        done
        _rl_pass "$name"
    }
    _pm "$five" "$seven"
    _pm_want pace-marker-default "5h ▰┃▰▰▰▰▱▱▱▱▱ 50% 4h30m" "7d ▰▰▱▱▱▱▱┃▱▱▱ 26% 1d12h"
    _pm_lacks pace-marker-replaces-arrow "↑" "→"
    # Ahead of the clock is coral, behind is neutral text gray.
    raw=$(tail -1 "$out"); name=pace-marker-colors
    if _has "$raw" $'\e[38;2;225;150;150m┃' && _has "$raw" $'\e[38;2;170;170;170m┃'; then _rl_pass "$name"
    else _rl_fail "$name" "marker colors wrong: $(printf '%s' "$raw" | cat -v | tail -c 900)"; fi
    _pm "$five" "$seven" STATUSLINE_PACE=1
    _pm_want pace-marker-legacy-1 "▰┃▰▰▰▰▱▱▱▱▱ 50%"
    _pm "$five" "$seven" STATUSLINE_BAR_WIDTH=5
    _pm_want pace-marker-five-cells "▰┃▰▱▱▱ 50%" "▰▱▱┃▱▱ 26%"
    _pm "$five" "$seven" STATUSLINE_PACE=arrow STATUSLINE_BAR_WIDTH=5
    _pm_want pace-arrow-mode "5h ▰▰▱▱▱ 50%↑ 4h30m" "7d ▰▱▱▱▱ 26% 1d12h"
    _pm_lacks pace-arrow-mode-no-marker "┃"
    _pm "$five" "$seven" STATUSLINE_PACE=0
    _pm_lacks pace-off "┃" "↑" "→"
    # Missing, already passed, and more than one window away: no position known.
    _pm 0 1699999000; _pm_lacks pace-marker-no-reset "┃"
    _pm 1700018001 1700604801; _pm_lacks pace-marker-implausible-reset "┃"
    # The first seconds of a window still draw a marker, after the first cell.
    _pm 1700017990 1700604790; _pm_want pace-marker-window-start "5h ▰┃▰" "7d ▰┃▰"
    # Bar length: default for junk, clamped to 5..20, zero-padding is decimal.
    local spec
    for spec in junk:10 -3:10 0:5 3:5 08:8 12:12 99:20; do
        _pm "$five" "$seven" STATUSLINE_PACE=0 STATUSLINE_BAR_WIDTH="${spec%%:*}"
        w=$(printf '%s' "$l2" | perl -CS -Mutf8 -ne 'print length($1) if /5h ([\x{25b0}\x{25b1}]+)/')
        name="bar-width-${spec%%:*}"
        if [ "$w" = "${spec##*:}" ]; then _rl_pass "$name"; else _rl_fail "$name" "wanted ${spec##*:} cells, got $w: $l2"; fi
    done
    # A window whose reset has passed projects nothing, in arrow mode either.
    (cd "$SCRATCH" && _rl_json 99 1699999000 99 1699999000 | env STATUSLINE_THEME=classic STATUSLINE_WIDTH=300 \
        STATUSLINE_RL_SHARE=0 STATUSLINE_PACE=arrow bash "$STATUSLINE") >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); _pm_lacks pace-arrow-after-reset "↑" "→"
    # Zero-padded values pass the GPT cache validator; they are decimal.
    _pm_gpt() {  # cache-line [env...]
        printf '%s\n' "$1" >"$SCRATCH/pm.gpt"; shift
        (cd "$SCRATCH" && _gpt_json gpt-5.6-sol | env STATUSLINE_THEME=classic STATUSLINE_WIDTH=300 STATUSLINE_GPT_LIMITS=1 \
            CC_STATUSLINE_GPT_CACHE="$SCRATCH/pm.gpt" CC_STATUSLINE_RL_CACHE="$SCRATCH/pm.rl" "$@" bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out"); [ -s "$err" ] && l2="STDERR $(head -1 "$err")"
    }
    _pm_gpt '50|01700009000|018000||||1699999990'
    _pm_want pace-marker-zero-padded "5h ▰▰▰▰▰┃▱▱▱▱▱ 50% 2h30m"
    # Exact growth boundary. R5 is the full line 2 at 5 cells, trailing space and
    # right cap included, so with margin 0 a width of R5+k has k columns to give.
    local r5 k cells got
    _pm_cells() { printf '%s' "$l2" | perl -CS -Mutf8 -ne 'print length($1) if /7d ([\x{25b0}\x{25b1}]+)/'; }
    _pm_gpt '|||26|1700129600|604800|1699999990' STATUSLINE_PACE=0 STATUSLINE_BAR_WIDTH=5
    r5=$(sed -n 2p "$out" | vis_cols)
    for k in 0 1 2 15 16; do
        _pm_gpt '|||26|1700129600|604800|1699999990' STATUSLINE_PACE=0 STATUSLINE_BAR_WIDTH=20 \
            STATUSLINE_GLYPH_MARGIN=0 STATUSLINE_WIDTH="$((r5 + k))"
        cells=$((5 + k)); [ "$cells" -gt 20 ] && cells=20
        got="$(_pm_cells)/$(sed -n 2p "$out" | vis_cols)"; name="bar-growth-gpt-one-window-plus-$k"
        if [ "$got" = "$cells/$((r5 + cells - 5))" ]; then _rl_pass "$name"
        else _rl_fail "$name" "wanted $cells/$((r5 + cells - 5)) cells/columns, got $got: $l2"; fi
    done
    # Two windows competing with the hit rate, the cache timer and the service
    # icon: all stay, an odd leftover column stays unused, nothing overflows.
    printf 'operational\n' >"$SCRATCH/pm.svc"
    _pm_full() {
        (cd "$SCRATCH" && _rl_json 50 "$five" 26 "$seven" | jq -c '.context_window.current_usage =
            {input_tokens: 1000, cache_creation_input_tokens: 4000, cache_read_input_tokens: 95000}
            | .prompt_cache = {caching_observed: true, warm: true, ttl: "5m", expires_at: 1700000200}' \
            | env STATUSLINE_THEME=classic STATUSLINE_RL_SHARE=0 STATUSLINE_CACHE=1 STATUSLINE_GLYPH_MARGIN=0 \
              STATUSLINE_PACE=0 CC_STATUSLINE_SVC_CACHE="$SCRATCH/pm.svc" "$@" bash "$STATUSLINE") >"$out" 2>"$err"
        l2=$(_rl_l2 "$out"); [ -s "$err" ] && l2="STDERR $(head -1 "$err")"
    }
    _pm_full STATUSLINE_WIDTH=300 STATUSLINE_BAR_WIDTH=5
    r5=$(sed -n 2p "$out" | vis_cols)
    _pm_want bar-growth-full-line-fixture "95%" "4m·5m" "✓"
    for k in 0 1 2 5 30; do
        _pm_full STATUSLINE_WIDTH="$((r5 + k))" STATUSLINE_BAR_WIDTH=20
        cells=$((5 + k / 2)); w=$((r5 + 2 * (k / 2)))
        got="$(_pm_cells)/$(sed -n 2p "$out" | vis_cols)"; name="bar-growth-full-line-plus-$k"
        if [ "$got" = "$cells/$w" ] && _has "$l2" "95%" && _has "$l2" "4m·5m" && _has "$l2" "✓"; then _rl_pass "$name"
        else _rl_fail "$name" "wanted $cells/$w cells/columns, got $got: $l2"; fi
    done
    # Growing must never displace anything or overflow: at every width, line 2
    # with its bars removed is the same as with 5-cell bars.
    name=bar-growth-displaces-nothing; local bad="" grew=0 sizes=""
    for ((width = 72; width <= 132; width += 3)); do
        for small in 5 10; do
            (cd "$SCRATCH" && _rl_json_rich | env STATUSLINE_THEME=classic STATUSLINE_WIDTH="$width" STATUSLINE_RL_SHARE=0 \
                STATUSLINE_BAR_WIDTH="$small" bash "$STATUSLINE") >"$out.$small" 2>"$err"
            w=$(sed -n 2p "$out.$small" | vis_cols)
            [ -s "$err" ] && bad="$width: stderr"
            [ "$w" -gt "$width" ] && bad="$width: $w columns"
        done
        l2=$(_rl_l2 "$out.10" | perl -CS -Mutf8 -pe 's/[\x{25b0}\x{25b1}\x{2503}]+//g; s/\s+$//')
        want=$(_rl_l2 "$out.5" | perl -CS -Mutf8 -pe 's/[\x{25b0}\x{25b1}\x{2503}]+//g; s/\s+$//')
        [ "$l2" = "$want" ] || bad="$width: '$l2' vs '$want'"
        w=$(_rl_l2 "$out.10" | perl -CS -Mutf8 -ne 'print length($1) if /5h ([\x{25b0}\x{25b1}\x{2503}]+)/')
        sizes+=" ${w:-0}"; [ "${w:-0}" = 11 ] && grew=1
    done
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"
    elif [ "$grew" = 0 ]; then _rl_fail "$name" "bars never reached full length:$sizes"
    else _rl_pass "$name"; fi
}

phone_layout_tests() {
    printf '\n'
    printf 'phone-layout tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local out err l2 name w1 w2 lines

    _phone_run() {  # _phone_run <out> <err> <cols-env...> -- runs one render
        local o="$1" e="$2"; shift 2
        ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
            | env "$@" bash "$STATUSLINE" ) >"$o" 2>"$e"
    }
    _w() { sed -n "$2p" "$1" | vis_cols; }

    # 1. COLUMNS=46 -> phone layout, both lines inside the viewport, line 2
    #    carries the account-window percentages and the 5h reset countdown.
    name="phone-cols-46"; out="$SCRATCH/ph1.out"; err="$SCRATCH/ph1.err"
    _phone_run "$out" "$err" COLUMNS=46 CC_STATUSLINE_RL_CACHE="$SCRATCH/ph1.cache"
    lines=$(wc -l <"$out" | tr -d ' '); w1=$(_w "$out" 1); w2=$(_w "$out" 2)
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$lines" -ne 2 ]; then _phone_fail "$name" "expected 2 lines, got $lines"
    elif [ "$w1" -gt 45 ] || [ "$w2" -gt 45 ]; then
        _phone_fail "$name" "line widths $w1/$w2 exceed COLUMNS-1 (45)"
    elif ! _has "$l2" "5h " || ! _has "$l2" "7d "; then
        _phone_fail "$name" "line 2 missing 5h/7d: $l2"
    elif _has "$l2" "Opus"; then
        _phone_fail "$name" "line 2 still carries wide-layout segments: $l2"
    else _phone_pass "$name"; fi

    # 2. Wide viewport -> untouched wide render (model + context still present).
    name="phone-cols-wide"; out="$SCRATCH/ph2.out"; err="$SCRATCH/ph2.err"
    _phone_run "$out" "$err" COLUMNS=200 CC_STATUSLINE_RL_CACHE="$SCRATCH/ph2.cache"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "Opus"; then
        _phone_fail "$name" "wide viewport lost the context segment: $l2"
    else _phone_pass "$name"; fi

    # 3. STATUSLINE_WIDTH stays a cap: a wide COLUMNS must not raise it.
    name="phone-width-is-a-cap"; out="$SCRATCH/ph3.out"; err="$SCRATCH/ph3.err"
    _phone_run "$out" "$err" COLUMNS=300 STATUSLINE_WIDTH=70 CC_STATUSLINE_RL_CACHE="$SCRATCH/ph3.cache"
    w1=$(_w "$out" 1); w2=$(_w "$out" 2)
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$w1" -gt 70 ] || [ "$w2" -gt 70 ]; then
        _phone_fail "$name" "COLUMNS raised the cap: $w1/$w2 > 70"
    else _phone_pass "$name"; fi

    # 4. Forced phone layout on a wide viewport.
    name="phone-forced"; out="$SCRATCH/ph4.out"; err="$SCRATCH/ph4.err"
    _phone_run "$out" "$err" COLUMNS=200 STATUSLINE_LAYOUT=phone CC_STATUSLINE_RL_CACHE="$SCRATCH/ph4.cache"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "Opus"; then
        _phone_fail "$name" "STATUSLINE_LAYOUT=phone still rendered the wide line 2: $l2"
    else _phone_pass "$name"; fi

    # 5. Forced wide layout on a narrow viewport (escape hatch).
    name="phone-forced-wide"; out="$SCRATCH/ph5.out"; err="$SCRATCH/ph5.err"
    _phone_run "$out" "$err" COLUMNS=46 STATUSLINE_LAYOUT=wide CC_STATUSLINE_RL_CACHE="$SCRATCH/ph5.cache"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "Opus"; then
        _phone_fail "$name" "STATUSLINE_LAYOUT=wide dropped the model segment: $l2"
    else _phone_pass "$name"; fi

    # 6. The layout FILE flips a wide viewport to phone. This is the escape
    #     hatch for clients that report NO viewport; auto-detection covers the
    #     normal case, since COLUMNS reports the viewing client's width (see
    #     KNOWN_ISSUES). Env var still wins over the file.
    name="phone-layout-file"; out="$SCRATCH/ph7.out"; err="$SCRATCH/ph7.err"
    mkdir -p "$SCRATCH/xdg/cc-statusline"
    printf 'phone\n' > "$SCRATCH/xdg/cc-statusline/layout"
    _phone_run "$out" "$err" COLUMNS=200 XDG_CONFIG_HOME="$SCRATCH/xdg" \
        CC_STATUSLINE_RL_CACHE="$SCRATCH/ph7.cache"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l2" "Opus"; then
        _phone_fail "$name" "layout file ignored, wide line 2 rendered: $l2"
    else _phone_pass "$name"; fi

    # 7. The env var still beats the file.
    name="phone-layout-file-env-wins"; out="$SCRATCH/ph8.out"; err="$SCRATCH/ph8.err"
    _phone_run "$out" "$err" COLUMNS=200 XDG_CONFIG_HOME="$SCRATCH/xdg" \
        STATUSLINE_LAYOUT=wide CC_STATUSLINE_RL_CACHE="$SCRATCH/ph8.cache"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "Opus"; then
        _phone_fail "$name" "env var did not override the layout file: $l2"
    else _phone_pass "$name"; fi

    # 8. Phone layout with no rate limits at all -> context fallback, not an
    #    empty band.
    name="phone-no-rate-limits"; out="$SCRATCH/ph6.out"; err="$SCRATCH/ph6.err"
    ( cd "$SCRATCH" && _rl_json_norl \
        | env COLUMNS=46 CC_STATUSLINE_RL_CACHE="$SCRATCH/ph6.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out")
    if [ -s "$err" ]; then _phone_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l2" "ctx "; then
        _phone_fail "$name" "expected the ctx fallback on line 2, got: $l2"
    else _phone_pass "$name"; fi
}
_phone_pass() { _rl_pass "$1"; }
_phone_fail() { _rl_fail "$1" "$2"; }

# ── Phone truncation-ladder tests ──────────────────────────────────────────
# The ladder (DIRLEAF -> BRANCH -> GITST -> DIR -> BRANCHDROP -> DIRHARD) had NO
# coverage when it shipped: every other phone test runs from $SCRATCH, which is
# not a git repo, so BRANCH and GIT_STATUS are empty and line 1 is ~16 columns.
# Two blocking bugs lived in exactly that blind spot: a short branch collapsed to
# a bare ".." (bash returns the empty string for an over-long negative offset),
# and the ladder could bottom out over budget so a NARROWER viewport rendered a
# WIDER line. These tests need a real git repo with a real branch to reach it.
phone_truncation_tests() {
    printf '\n'
    printf 'phone truncation-ladder tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local repo="$SCRATCH/ladder-repo"
    local leaf="a-very-long-worktree-leaf-name"
    local wd="$repo/$leaf"
    mkdir -p "$wd"
    ( cd "$repo" && git init -q -b main . && git -c user.email=t@t -c user.name=t \
        commit -q --allow-empty -m init ) >/dev/null 2>&1

    local name out err cols cap widest line stripped
    local json='{"model":{"display_name":"Claude Opus 5","id":"opus"},"cwd":"WD",'
    json+='"context_window":{"remaining_percentage":50,"context_window_size":1000000},'
    json+='"cost":{"total_duration_ms":300000},"session_id":"ladder"}'

    _ladder_render() {  # _ladder_render <cols> <outfile> <errfile>
        printf '%s' "${json/WD/$wd}" \
            | ( cd "$wd" && env COLUMNS="$1" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/ladder.cache" bash "$STATUSLINE" ) \
              >"$2" 2>"$3"
    }
    _widest() {  # _widest <outfile> -> max visible columns across both lines
        local w=0 c
        while IFS= read -r line; do
            c=$(printf '%s' "$line" | vis_cols)
            [ "$c" -gt "$w" ] && w=$c
        done <"$1"
        printf '%s' "$w"
    }

    # 1. A short branch must SURVIVE the ladder, not collapse to "..". The dir is
    #    long enough that line 1 genuinely overflows, so the BRANCH step runs.
    #    An 8-char branch is the regression case that used to GROW to 10 chars.
    local br
    for br in main develop release1; do
        name="ladder-short-branch-$br"
        out="$SCRATCH/lad-$br.out"; err="$SCRATCH/lad-$br.err"
        ( cd "$repo" && git checkout -q -B "$br" ) >/dev/null 2>&1
        _ladder_render 44 "$out" "$err"
        stripped=$(sed -n '1p' "$out" | _strip_ansi)
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif ! _has "$stripped" "$br"; then
            _rl_fail "$name" "branch '$br' did not survive truncation: $stripped"
        elif _has "$stripped" "..$br"; then
            # Containing the name is not enough: "..release1" contains
            # "release1" while being two columns WIDER than the untrimmed name,
            # so a substring check alone cannot see the growth regression.
            _rl_fail "$name" "branch '$br' was widened to '..$br' by the trim step: $stripped"
        elif [ "$(_widest "$out")" -gt 43 ]; then
            _rl_fail "$name" "line exceeds COLUMNS-1: $(_widest "$out") > 43"
        else _rl_pass "$name"; fi
    done

    # 2. Convergence across the whole accepted COLUMNS range, with a branch and
    #    leaf both long enough to force every rung. The ladder must never leave
    #    a line wider than the viewport, at ANY width the code accepts.
    ( cd "$repo" && git checkout -q -B devmetaminds/feature/really-long-branch-name-here ) >/dev/null 2>&1
    name="ladder-converges"
    local failed_at=""
    for cols in 20 22 26 30 32 36 40 44 50 60 80; do
        out="$SCRATCH/lad-c$cols.out"; err="$SCRATCH/lad-c$cols.err"
        _ladder_render "$cols" "$out" "$err"
        cap=$((cols - 1))
        widest=$(_widest "$out")
        if [ -s "$err" ]; then failed_at="COLUMNS=$cols stderr: $(head -1 "$err")"; break; fi
        if [ "$(wc -l <"$out" | tr -d ' ')" -ne 2 ]; then
            failed_at="COLUMNS=$cols produced $(wc -l <"$out" | tr -d ' ') lines"; break
        fi
        if [ "$widest" -gt "$cap" ]; then
            failed_at="COLUMNS=$cols rendered $widest cols (cap $cap)"; break
        fi
    done
    if [ -n "$failed_at" ]; then _rl_fail "$name" "$failed_at"; else _rl_pass "$name"; fi

    # 3. Monotonicity: a narrower viewport must never render a WIDER line. This
    #    is the property the non-convergent ladder violated (30 cols -> 51 wide,
    #    while 40 cols -> 38 wide), and a width-cap assertion alone misses it
    #    whenever both widths happen to sit under their own caps.
    name="ladder-monotonic"
    local prev=0 cur bad=""
    for cols in 20 26 30 36 44 60 80; do
        out="$SCRATCH/lad-m$cols.out"; err="$SCRATCH/lad-m$cols.err"
        _ladder_render "$cols" "$out" "$err"
        cur=$(_widest "$out")
        if [ "$cur" -lt "$prev" ]; then
            bad="COLUMNS=$cols rendered $cur cols, narrower than the previous step's $prev"
        fi
        prev=$cur
    done
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"; else _rl_pass "$name"; fi

    # 3b. The viewport BAND. The tier is picked from the width, but only a
    #     measurement knows whether the wide render fits it: line 2's wide base
    #     (model, effort, clock, cost, context) has no truncation step, so just
    #     above the phone threshold every rate tier could be dropped and the
    #     line still overflowed, and the padding pass widened line 1 to match.
    #     Measured before the fallback: COLUMNS=61 rendered 74 columns. The band
    #     MOVES with the base, so a realistic payload (rate limits AND cost) is
    #     required; a bare payload has a base narrow enough to fit and the band
    #     does not exist for it. That is why this sweeps with _rl_json_rich.
    name="viewport-band"
    local band_fail=""
    for cols in $(seq 56 1 92); do
        out="$SCRATCH/band-$cols.out"; err="$SCRATCH/band-$cols.err"
        ( cd "$SCRATCH" && _rl_json_rich \
            | env COLUMNS="$cols" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/band-$cols.cache" bash "$STATUSLINE" ) \
            >"$out" 2>"$err"
        widest=$(_widest "$out")
        if [ -s "$err" ]; then band_fail="COLUMNS=$cols stderr: $(head -1 "$err")"; break; fi
        if [ "$widest" -gt "$((cols - 1))" ]; then
            band_fail="COLUMNS=$cols rendered $widest cols (cap $((cols - 1)))"; break
        fi
    done
    if [ -n "$band_fail" ]; then _rl_fail "$name" "$band_fail"; else _rl_pass "$name"; fi

    # 3c. Multibyte names, in whatever locale the suite is running. Bash counts
    #     BYTES for ${#s} and ${s: -n} when the locale is not UTF-8, while the
    #     width measurement counts codepoints, so under LC_ALL=C a 3-byte-per-
    #     character name used to shed a third of what the ladder thought and the
    #     render overflowed (COLUMNS=20 -> 23 cols) with a half-cut character in
    #     it. This test only discriminates under LC_ALL=C, which is exactly what
    #     the second suite run provides.
    name="phone-multibyte-leaf"
    local mb_leaf="日本語のディレクトリ名前テスト-très-long"
    local mb_dir="$repo/$mb_leaf"
    mkdir -p "$mb_dir"
    local mb_fail=""
    for cols in 20 24 28 32 40 52; do
        out="$SCRATCH/mb-$cols.out"; err="$SCRATCH/mb-$cols.err"
        printf '%s' "${json/WD/$mb_dir}" \
            | ( cd "$mb_dir" && env COLUMNS="$cols" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/mb-$cols.cache" bash "$STATUSLINE" ) \
              >"$out" 2>"$err"
        widest=$(_widest "$out")
        if [ -s "$err" ]; then mb_fail="COLUMNS=$cols stderr: $(head -1 "$err")"; break; fi
        if [ "$widest" -gt "$((cols - 1))" ]; then
            mb_fail="COLUMNS=$cols rendered $widest cols (cap $((cols - 1)))"; break
        fi
        # Byte slicing cuts a multibyte character in half; assert the output is
        # still decodable rather than merely narrow.
        if ! perl -e 'use Encode; my $s = do { local $/; <STDIN> };
                      eval { Encode::decode("UTF-8", $s, Encode::FB_CROAK) }; exit($@ ? 1 : 0);' <"$out"; then
            mb_fail="COLUMNS=$cols emitted invalid UTF-8 (a character was cut mid-sequence)"; break
        fi
    done
    if [ -n "$mb_fail" ]; then _rl_fail "$name" "$mb_fail"; else _rl_pass "$name"; fi

    # 4. The leaf directory is the last thing standing: at a width where nothing
    #    else fits, line 1 must still carry part of it (identity beats
    #    provenance), and must not be blank or a bare "..".
    name="ladder-keeps-the-leaf"
    out="$SCRATCH/lad-leaf.out"; err="$SCRATCH/lad-leaf.err"
    _ladder_render 22 "$out" "$err"
    stripped=$(sed -n '1p' "$out" | _strip_ansi)
    case "$stripped" in
        *[a-z]*) _rl_pass "$name" ;;
        *) _rl_fail "$name" "line 1 lost the directory entirely at COLUMNS=22: '$stripped'" ;;
    esac
}

# ── Phone gap tests (mutation-derived) ─────────────────────────────────────
# Each of these kills a mutant that survived the rest of the suite: the render
# could lose the service-icon width reservation, collapse to a lower rate tier,
# drop the git dirty markers, or print a constant context percentage, and every
# other assertion stayed green. A test nobody can fail is documentation, so
# these were written FROM the surviving mutants rather than from the feature
# description. Derived from the tester's proposed guards.
phone_gap_tests() {
    printf '\n'
    printf 'phone gap tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local name out err l1 l2 c w bad

    # The badge fixture is shared by G4 and G6, so it is built once up here.
    local bh="$SCRATCH/badge-home"
    mkdir -p "$bh/.claude"
    printf '{"oauthAccount":{"accountUuid":"11111111-2222-3333-4444-555555555555"}}\n' > "$bh/.claude.json"
    printf '{"enabled":true,"profiles":{"11111111-2222-3333-4444-555555555555":{"label":"very-long-account-label-here","color":"blue"}}}\n' \
        > "$bh/.claude/profile-labels.json"

    # G1. The service icon's width is reserved BEFORE the rate tier is chosen
    #     (AVAIL = TARGET - BASE_W - SVC_W). Nothing else in the suite seeds the
    #     service cache in phone mode, so dropping SVC_W from that subtraction
    #     shipped silently; with the cache seeded it overflows at 34/38/39/40.
    name="phone-svc-reserved"; bad=""
    printf 'operational\n' > "$SCRATCH/svc-seeded"
    for c in 34 38 39 40; do
        out="$SCRATCH/svc$c.out"; err="$SCRATCH/svc$c.err"
        ( cd "$SCRATCH" && _rl_json 100 1700009660 100 1700361000 \
            | env COLUMNS="$c" CC_STATUSLINE_SVC_CACHE="$SCRATCH/svc-seeded" \
                  XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/svc$c.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
        if [ -s "$err" ]; then bad="COLUMNS=$c stderr: $(head -1 "$err")"; break; fi
        _has "$l2" "✓" || { bad="COLUMNS=$c lost the service icon"; break; }
        w=$(sed -n '2p' "$out" | vis_cols)
        if [ "$w" -gt "$((c - 1))" ]; then bad="COLUMNS=$c line 2 is $w cols (cap $((c-1)))"; break; fi
    done
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"; else _rl_pass "$name"; fi

    # G2. Tier selection must actually DIFFER by width. "line 2 contains 5h and
    #     7d" passes for every tier, so a render that silently collapsed to the
    #     minimal tier was invisible: assert the countdown is present at 46 and
    #     that both windows survive at 30.
    name="phone-tier-detail"; bad=""
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env COLUMNS=46 XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/t46.cache" bash "$STATUSLINE" ) \
        >"$SCRATCH/t46.out" 2>"$SCRATCH/t46.err"
    l2=$(_rl_l2 "$SCRATCH/t46.out")
    # Pin BOTH countdowns by value, not the ↻ glyph: the compact tier still
    # carries one ↻, so asserting the glyph passes on a render that silently
    # dropped the 5h countdown and fell back a tier. Verified: that mutant
    # survives a glyph check and dies against these two.
    _has "$l2" "↻2h41m" || bad="COLUMNS=46 lost the 5h reset countdown: $l2"
    _has "$l2" "↻4d4h"  || bad="${bad:-COLUMNS=46 lost the 7d reset countdown: $l2}"
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env COLUMNS=30 XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/t30.cache" bash "$STATUSLINE" ) \
        >"$SCRATCH/t30.out" 2>"$SCRATCH/t30.err"
    l2=$(_rl_l2 "$SCRATCH/t30.out")
    { _has "$l2" "5h " && _has "$l2" "7d "; } || bad="${bad:-COLUMNS=30 dropped a window: $l2}"
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"; else _rl_pass "$name"; fi

    # G3. Phone line 1 keeps the git dirty markers when they fit, and the ctx
    #     fallback shows the REAL percentage rather than a constant.
    name="phone-l1-dirty-markers"
    local dr="$SCRATCH/dirty-repo"
    mkdir -p "$dr"
    ( cd "$dr" && git init -q -b main . && git -c user.email=t@t -c user.name=t \
        commit -q --allow-empty -m init && : > untracked ) >/dev/null 2>&1
    printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},"cwd":"%s",' "$dr" \
        > "$SCRATCH/dirty.json"
    printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000},' \
        >> "$SCRATCH/dirty.json"
    printf '"cost":{"total_duration_ms":300000},"session_id":"d"}' >> "$SCRATCH/dirty.json"
    ( cd "$dr" && env COLUMNS=46 XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
        CC_STATUSLINE_RL_CACHE="$SCRATCH/dirty.cache" bash "$STATUSLINE" <"$SCRATCH/dirty.json" ) \
        >"$SCRATCH/dirty.out" 2>"$SCRATCH/dirty.err"
    l1=$(sed -n '1p' "$SCRATCH/dirty.out" | _strip_ansi)
    l2=$(_rl_l2 "$SCRATCH/dirty.out")
    if [ -s "$SCRATCH/dirty.err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$SCRATCH/dirty.err")"
    elif ! _has "$l1" "?1"; then _rl_fail "$name" "line 1 lost the dirty marker: $l1"
    elif ! _has "$l2" "ctx 50%"; then _rl_fail "$name" "ctx fallback lost the real percentage: $l2"
    else _rl_pass "$name"; fi

    # G5. The service icon's width is also part of the WIDE-BASE FALLBACK
    #     condition (BASE_W + SVC_W > TARGET). Dropping the SVC_W term there
    #     leaves the suite green and overflows by up to 3 columns at 72-74 with
    #     a seeded service cache, because nothing else in the suite ever writes
    #     one. This is a different mutant from G1, which guards the AVAIL
    #     reservation; both terms are load-bearing and neither implies the other.
    name="phone-fallback-reserves-svc"; bad=""
    for c in 72 73 74; do
        out="$SCRATCH/fbsvc$c.out"; err="$SCRATCH/fbsvc$c.err"
        ( cd "$SCRATCH" && _rl_json_rich \
            | env COLUMNS="$c" CC_STATUSLINE_SVC_CACHE="$SCRATCH/svc-seeded" \
                  XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/fbsvc$c.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
        if [ -s "$err" ]; then bad="COLUMNS=$c stderr: $(head -1 "$err")"; break; fi
        w=$(_widest "$out")
        if [ "$w" -gt "$((c - 1))" ]; then bad="COLUMNS=$c rendered $w cols (cap $((c-1)))"; break; fi
    done
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"; else _rl_pass "$name"; fi

    # G6. The phone ctx fallback must be SHEDDABLE. Appended to line 2's base it
    #     could not be dropped by anything, so with a badge and no rate limits
    #     every viewport from 20 to 23 rendered 23 columns and the padding pass
    #     widened line 1 to match. Needs all three conditions at once (badge on,
    #     no rate limits, very narrow), which is why no other test sees it.
    name="phone-ctx-fallback-sheds"; bad=""
    printf '{"model":{"display_name":"Claude Opus 4.6","id":"opus"},"cwd":"/work/proj/leaf",' \
        > "$SCRATCH/norl-badge.json"
    printf '"context_window":{"remaining_percentage":0,"context_window_size":1000000},' \
        >> "$SCRATCH/norl-badge.json"
    printf '"cost":{"total_duration_ms":300000},"session_id":"ctxfb"}' >> "$SCRATCH/norl-badge.json"
    for c in 20 21 22 23 24 30; do
        out="$SCRATCH/ctxfb$c.out"; err="$SCRATCH/ctxfb$c.err"
        ( cd "$SCRATCH" && env COLUMNS="$c" HOME="$bh" STATUSLINE_PROFILE=1 \
            XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
            CC_STATUSLINE_RL_CACHE="$SCRATCH/ctxfb$c.cache" \
            bash "$STATUSLINE" <"$SCRATCH/norl-badge.json" ) >"$out" 2>"$err"
        if [ -s "$err" ]; then bad="COLUMNS=$c stderr: $(head -1 "$err")"; break; fi
        if [ "$(wc -l <"$out" | tr -d ' ')" -ne 2 ]; then bad="COLUMNS=$c produced $(wc -l <"$out" | tr -d ' ') lines"; break; fi
        w=$(_widest "$out")
        if [ "$w" -gt "$((c - 1))" ]; then bad="COLUMNS=$c rendered $w cols (cap $((c-1)))"; break; fi
    done
    # ...and it must still be SHOWN where it fits, or "sheddable" would be
    # satisfied by never rendering it at all.
    if [ -z "$bad" ] && ! _has "$(_rl_l2 "$SCRATCH/ctxfb30.out")" "ctx "; then
        bad="COLUMNS=30 dropped the ctx fallback even though it fits"
    fi
    if [ -n "$bad" ]; then _rl_fail "$name" "$bad"; else _rl_pass "$name"; fi

    # G4. The account badge lives in the phone line-2 base, which no tier can
    #     shed. A long label must be capped AND marked as truncated, and must
    #     not displace the rate limits that are the reason line 2 exists.
    name="phone-badge-fits"
    out="$SCRATCH/badge.out"; err="$SCRATCH/badge.err"
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env COLUMNS=30 HOME="$bh" STATUSLINE_PROFILE=1 \
              XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/badge.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l2=$(_rl_l2 "$out"); w=$(sed -n '2p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$w" -gt 29 ]; then _rl_fail "$name" "badge pushed line 2 to $w cols at COLUMNS=30"
    elif ! _has "$l2" "5h"; then
        _rl_fail "$name" "badge displaced the rate limits: $l2"
    elif ! _has "$l2" "…"; then
        _rl_fail "$name" "a truncated badge is not marked as truncated: $l2"
    else _rl_pass "$name"; fi
}

# ── GitHub service-status tests ────────────────────────────────────────────
# The opt-in (STATUSLINE_GITHUB_STATUS=1) line-1 icon: same glyph vocabulary as
# the Claude icon, but only on a repo with a github.com remote. Covers the
# cache->glyph mapping (via the CC_STATUSLINE_GH_CACHE seam, which stands in for
# the remote probe), default-off, and the real git-remote probe both ways.
github_status_tests() {
    printf '\n'
    printf 'github status tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local name out err l1 spec cacheline want statedir
    local nofetch="$SCRATCH/no-such-gh-fetcher.sh"
    local gh_repo="$SCRATCH/gh-repo" nongh_repo="$SCRATCH/nongh-repo"
    statedir="$SCRATCH/gh-state/cc-statusline-$(id -u)"

    mkdir -p "$gh_repo" "$nongh_repo" "$statedir"
    ( cd "$gh_repo" && git init -q -b main . && git -c user.email=t@t -c user.name=t \
        commit -q --allow-empty -m init \
        && git remote add origin https://github.com/vtmocanu/cc-statusline.git ) >/dev/null 2>&1
    ( cd "$nongh_repo" && git init -q -b main . && git -c user.email=t@t -c user.name=t \
        commit -q --allow-empty -m init \
        && git remote add origin https://gitlab.com/vtmocanu/thing.git ) >/dev/null 2>&1

    _gh_json() {  # _gh_json <cwd>
        printf '{"model":{"display_name":"Claude Opus 5","id":"opus"},"cwd":"%s",' "$1"
        printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000},'
        printf '"cost":{"total_duration_ms":300000},"session_id":"gh"}'
    }
    _gh_l1() { sed -n '1p' "$1" | _strip_ansi; }

    # A. Each cache state maps to the right glyph on line 1. Runs from a
    #    non-repo scratch cwd (no branch), so only the seeded status can add a
    #    glyph; the CC_STATUSLINE_GH_CACHE seam stands in for the remote probe.
    for spec in "operational=✓" \
                "incident:GitHub Actions incident=⚠" \
                "degraded_performance:x:Actions=~" \
                "partial_outage:x:Pages=✗" \
                "major_outage:x:Git Operations=✗"; do
        cacheline="${spec%=*}"; want="${spec##*=}"
        name="gh-glyph-$cacheline"
        out="$SCRATCH/ghg.out"; err="$SCRATCH/ghg.err"
        printf '%s\n' "$cacheline" > "$SCRATCH/gh-seam-cache"
        ( cd "$SCRATCH" && _gh_json "$SCRATCH" \
            | env STATUSLINE_GITHUB_STATUS=1 CC_STATUSLINE_GH_CACHE="$SCRATCH/gh-seam-cache" \
                  CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/gh.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
        l1=$(_gh_l1 "$out")
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif ! _has "$l1" "$want"; then _rl_fail "$name" "line 1 missing '$want' glyph: $l1"
        else _rl_pass "$name"; fi
    done

    # B. Opt-OUT: STATUSLINE_GITHUB_STATUS=0 must suppress the icon (and its
    #    separator) even on a github repo with a seeded cache.
    name="gh-explicit-off"; out="$SCRATCH/ghoff.out"; err="$SCRATCH/ghoff.err"
    printf 'major_outage:x:Git\n' > "$SCRATCH/gh-seam-cache"
    ( cd "$SCRATCH" && _gh_json "$SCRATCH" \
        | env STATUSLINE_GITHUB_STATUS=0 CC_STATUSLINE_GH_CACHE="$SCRATCH/gh-seam-cache" \
              CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/gh.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l1=$(_gh_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "✗"; then _rl_fail "$name" "icon shown while opted out (=0): $l1"
    else _rl_pass "$name"; fi

    # C. Default ON via the real git-remote probe: with the var UNSET and a
    #    github.com origin, the icon shows, reading the DEFAULT cache path (no
    #    seam). XDG_RUNTIME_DIR points _state_dir at a scratch dir whose
    #    github-status file is pre-seeded.
    name="gh-default-on-github-remote"; out="$SCRATCH/ghp.out"; err="$SCRATCH/ghp.err"
    printf 'major_outage:x:Git\n' > "$statedir/github-status"
    ( cd "$gh_repo" && _gh_json "$gh_repo" \
        | env XDG_RUNTIME_DIR="$SCRATCH/gh-state" \
              CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/ghp.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l1=$(_gh_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "✗"; then _rl_fail "$name" "github remote did not show the icon by default: $l1"
    else _rl_pass "$name"; fi

    # D. Real probe, NON-github origin -> no icon even by default with a seeded
    #    default cache (repo-scoping: GitHub health only where you push it).
    name="gh-nongithub-remote-no-icon"; out="$SCRATCH/ghn.out"; err="$SCRATCH/ghn.err"
    ( cd "$nongh_repo" && _gh_json "$nongh_repo" \
        | env XDG_RUNTIME_DIR="$SCRATCH/gh-state" \
              CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/ghn.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    l1=$(_gh_l1 "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "✗"; then _rl_fail "$name" "non-github repo showed the icon: $l1"
    else _rl_pass "$name"; fi

    # E. OSC 8 hyperlink on the glyph: on by default, wraps the icon in an
    #    \e]8;; ... link to githubstatus.com; STATUSLINE_HYPERLINKS=0 drops the
    #    escape while keeping the glyph. Asserts against the RAW line 1 (not
    #    _strip_ansi, which now strips OSC 8), and confirms the glyph survives.
    local raw1
    printf 'operational\n' > "$SCRATCH/gh-seam-cache"
    name="gh-hyperlink-default-on"; out="$SCRATCH/ghl.out"; err="$SCRATCH/ghl.err"
    ( cd "$SCRATCH" && _gh_json "$SCRATCH" \
        | env STATUSLINE_GITHUB_STATUS=1 CC_STATUSLINE_GH_CACHE="$SCRATCH/gh-seam-cache" \
              CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/ghl.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    raw1=$(sed -n '1p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$raw1" "8;;https://www.githubstatus.com"; then
        _rl_fail "$name" "line 1 has no OSC 8 link to githubstatus.com"
    elif ! _has "$(_gh_l1 "$out")" "✓"; then
        _rl_fail "$name" "glyph missing under the hyperlink"
    else _rl_pass "$name"; fi

    name="gh-hyperlink-opt-out"; out="$SCRATCH/ghlo.out"; err="$SCRATCH/ghlo.err"
    ( cd "$SCRATCH" && _gh_json "$SCRATCH" \
        | env STATUSLINE_GITHUB_STATUS=1 STATUSLINE_HYPERLINKS=0 \
              CC_STATUSLINE_GH_CACHE="$SCRATCH/gh-seam-cache" \
              CC_STATUSLINE_GH_FETCH="$nofetch" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/ghlo.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    raw1=$(sed -n '1p' "$out")
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$raw1" "8;;"; then _rl_fail "$name" "OSC 8 emitted while opted out (=0)"
    elif ! _has "$(_gh_l1 "$out")" "✓"; then _rl_fail "$name" "glyph dropped when hyperlinks off"
    else _rl_pass "$name"; fi
}

# ── Session name/title tests ───────────────────────────────────────────────
# Line 1 carries two distinct native identifiers:
#   @handle  the addressable name peers message (SendMessage to:), read ONLY from
#            Claude Code's per-session registry (~/.claude/sessions/<pid>.json
#            .name, keyed by .sessionId), via the CC_STATUSLINE_SESSIONS_DIR seam
#            so the suite never reads the real registry.
#   topic    the descriptive session title, read from the stdin .session_name
#            (Claude Code's /rename value or auto-generated title).
# The handle remains registry-only. Auto titles are remembered separately;
# a user rename retrieves that stored description and never replaces it. Covers both sources, both opt-outs
# (STATUSLINE_SESSION_NAME / STATUSLINE_TOPIC), coexistence, absence, and
# control-byte stripping of each user-controlled value.
session_name_tests() {
    printf '\n'
    printf 'session name/title tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local name out err l1 reg home esc
    reg="$SCRATCH/sess-reg"
    home="$SCRATCH/sess-home"; mkdir -p "$home/.claude"
    # A JSON escape for ESC (U+001B) built without a literal backslash-u in the
    # source, so jq decodes it to a real byte the statusline must strip.
    esc="$(printf '\\')u001b"

    _sess_json() {  # _sess_json <session_id> [session_name]  (name may hold $esc)
        printf '{"model":{"display_name":"Claude Opus 5","id":"opus"},"cwd":"/home/test/sess",'
        printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000},'
        printf '"cost":{"total_duration_ms":300000},"session_id":"%s"' "$1"
        [ -n "${2:-}" ] && printf ',"session_name":"%s"' "$2"
        printf '}'
    }
    _sess_reg() {  # _sess_reg <sessionId> <name-json>  (name-json may hold $esc)
        rm -rf "$reg"; mkdir -p "$reg"
        printf '{"pid":123,"sessionId":"%s","name":"%s","nameSource":"%s","status":"idle"}\n' \
            "$1" "$2" "${3:-derived}" > "$reg/123.json"
        # A second, non-matching entry proves the sessionId select is real.
        printf '{"pid":456,"sessionId":"other-sid","name":"other-99","status":"idle"}\n' \
            > "$reg/456.json"
    }
    _sess_run() {  # _sess_run <out> <err> <stdin-json> <env...>
        local o="$1" e="$2" j="$3"; shift 3
        ( cd "$SCRATCH" && printf '%s' "$j" \
            | env HOME="$home" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/sess.cache" "$@" \
                  bash "$STATUSLINE" ) >"$o" 2>"$e"
    }

    # 1. Registry .name is shown as the leading @handle, matched by sessionId.
    name="sess-handle-from-registry"; out="$SCRATCH/s1.out"; err="$SCRATCH/s1.err"
    _sess_reg "sid-1" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-1)" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "@uzi-60"; then _rl_fail "$name" "line 1 missing @uzi-60 handle: $l1"
    elif _has "$l1" "other-99"; then _rl_fail "$name" "non-matching registry entry leaked: $l1"
    else _rl_pass "$name"; fi

    # 2. The handle is registry-ONLY: a stdin .session_name with no registry match
    #    must NOT become a handle. It appears as the topic instead (no @).
    name="sess-handle-is-registry-only"; out="$SCRATCH/s2.out"; err="$SCRATCH/s2.err"
    _sess_reg "sid-other" "uzi-60"   # registry present, but no entry for sid-2
    _sess_run "$out" "$err" "$(_sess_json sid-2 lonely-title)" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "@"; then _rl_fail "$name" "session_name leaked in as a handle: $l1"
    elif ! _has "$l1" "lonely-title"; then _rl_fail "$name" "session_name not shown as the topic: $l1"
    else _rl_pass "$name"; fi

    # 3. Both together: registry handle AND the native title (topic) coexist, with
    #    the title kept out of the @ segment.
    name="sess-handle-and-title"; out="$SCRATCH/s3.out"; err="$SCRATCH/s3.err"
    _sess_reg "sid-3" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-3 Add-session-names)" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "@uzi-60"; then _rl_fail "$name" "handle missing: $l1"
    elif ! _has "$l1" "Add-session-names"; then _rl_fail "$name" "native title (topic) missing: $l1"
    elif _has "$l1" "@Add-session-names"; then _rl_fail "$name" "title bled into the handle: $l1"
    else _rl_pass "$name"; fi

    # 4. STATUSLINE_SESSION_NAME=0 hides the @handle; the topic still shows.
    name="sess-opt-out-handle"; out="$SCRATCH/s4.out"; err="$SCRATCH/s4.err"
    _sess_reg "sid-4" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-4 keep-topic)" \
        CC_STATUSLINE_SESSIONS_DIR="$reg" STATUSLINE_SESSION_NAME=0
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "@"; then _rl_fail "$name" "opt-out still rendered a handle: $l1"
    elif ! _has "$l1" "keep-topic"; then _rl_fail "$name" "opt-out also dropped the topic: $l1"
    else _rl_pass "$name"; fi

    # 5. STATUSLINE_TOPIC=0 hides the title; the @handle still shows.
    name="sess-opt-out-topic"; out="$SCRATCH/s5.out"; err="$SCRATCH/s5.err"
    _sess_reg "sid-5" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-5 drop-this-title)" \
        CC_STATUSLINE_SESSIONS_DIR="$reg" STATUSLINE_TOPIC=0
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "@uzi-60"; then _rl_fail "$name" "topic opt-out also dropped the handle: $l1"
    elif _has "$l1" "drop-this-title"; then _rl_fail "$name" "STATUSLINE_TOPIC=0 still showed the title: $l1"
    else _rl_pass "$name"; fi

    # 6. No registry match and no stdin title -> neither segment appears.
    name="sess-none"; out="$SCRATCH/s6.out"; err="$SCRATCH/s6.err"
    _sess_reg "sid-other" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-6)" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "@"; then _rl_fail "$name" "a handle appeared with no source: $l1"
    else _rl_pass "$name"; fi

    # 7. Control byte in the registry name (a crafted /rename value) is stripped:
    #    no raw ESC reaches the line, stderr stays empty, "evil" survives as @evil.
    name="sess-handle-control-bytes"; out="$SCRATCH/s7.out"; err="$SCRATCH/s7.err"
    _sess_reg "sid-7" "ev${esc}il"
    _sess_run "$out" "$err" "$(_sess_json sid-7)" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "@evil"; then _rl_fail "$name" "handle control byte not stripped cleanly: $l1"
    else _rl_pass "$name"; fi

    # 8. Control byte in the stdin title is stripped too (same guard, its own site):
    #    "safe" survives as the topic, no raw ESC, stderr empty.
    name="sess-title-control-bytes"; out="$SCRATCH/s8.out"; err="$SCRATCH/s8.err"
    _sess_reg "sid-other" "uzi-60"
    _sess_run "$out" "$err" "$(_sess_json sid-8 "sa${esc}fe")" CC_STATUSLINE_SESSIONS_DIR="$reg"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "safe"; then _rl_fail "$name" "title control byte not stripped cleanly: $l1"
    else _rl_pass "$name"; fi
    # Auto titles survive a /rename; registry identity is not itself a title.
    local titles="$SCRATCH/sess-titles" cache old_sig new_sig title longtitle
    mkdir -p "$titles"
    _sess_reg sid-auto buddy
    _sess_run "$out" "$err" "$(_sess_json sid-auto Original-auto-title)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi); cache="$titles/sid-auto"
    if [ ! -s "$err" ] && _has "$l1" 'Original-auto-title' && [ "$(cat "$cache")" = Original-auto-title ]; then _rl_pass title-auto-stored
    else _rl_fail title-auto-stored "title not displayed/stored: $l1"; fi
    old_sig=$(perl -e 'print join ":", (stat($ARGV[0]))[1,9]' "$cache")
    _sess_run "$out" "$err" "$(_sess_json sid-auto Original-auto-title)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    new_sig=$(perl -e 'print join ":", (stat($ARGV[0]))[1,9]' "$cache")
    if [ ! -s "$err" ] && [ "$old_sig" = "$new_sig" ]; then _rl_pass title-unchanged-no-write
    else _rl_fail title-unchanged-no-write "unchanged title was republished"; fi
    _sess_run "$out" "$err" "$(_sess_json sid-auto)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    if [ "$(cat "$cache")" = Original-auto-title ]; then _rl_pass title-empty-preserves-cache
    else _rl_fail title-empty-preserves-cache "empty frame erased remembered title"; fi
    _sess_reg sid-auto cc user
    _sess_run "$out" "$err" "$(_sess_json sid-auto cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" '@cc' && _has "$l1" 'Original-auto-title' && [ "$(cat "$cache")" = Original-auto-title ]; then _rl_pass title-renamed-with-cache
    else _rl_fail title-renamed-with-cache "rename replaced the auto description: $l1"; fi
    _sess_reg sid-cold cc user
    _sess_run "$out" "$err" "$(_sess_json sid-cold cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" '@cc' && ! _has "$l1" '│ cc' && [ ! -e "$titles/sid-cold" ]; then _rl_pass title-renamed-without-cache
    else _rl_fail title-renamed-without-cache "cold rename rendered/stored description: $l1"; fi
    _sess_reg sid-mismatch cc user
    _sess_run "$out" "$err" "$(_sess_json sid-mismatch Different-auto-title)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    if [ ! -s "$err" ] && [ "$(cat "$titles/sid-mismatch")" = Different-auto-title ]; then _rl_pass title-user-source-name-mismatch
    else _rl_fail title-user-source-name-mismatch "nameSource alone incorrectly treated title as rename"; fi

    for title in 'mixed-case' 'MIXED-CASE'; do
        _sess_reg sid-same Mixed-Case
        _sess_run "$out" "$err" "$(_sess_json sid-same "$title")" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
        l1=$(head -1 "$out" | _strip_ansi)
        if [ ! -s "$err" ] && _has "$l1" '@Mixed-Case' && ! _has "$l1" "│ $title"; then _rl_pass title-duplicate-case
        else _rl_fail title-duplicate-case "duplicate description remains: $l1"; fi
    done
    _sess_run "$out" "$err" "$(_sess_json sid-same MIXED-CASE)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles" STATUSLINE_SESSION_NAME=0
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && ! _has "$l1" '@Mixed-Case' && _has "$l1" 'MIXED-CASE'; then _rl_pass title-hidden-handle-keeps-description
    else _rl_fail title-hidden-handle-keeps-description "hidden handle suppressed title: $l1"; fi
    _sess_reg sid-unicode 'Équipe'
    _sess_run "$out" "$err" "$(_sess_json sid-unicode 'éQUIPE')" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" '@Équipe' && ! _has "$l1" 'éQUIPE'; then _rl_pass title-duplicate-unicode
    else _rl_fail title-duplicate-unicode "Unicode comparison failed: $l1"; fi
    _sess_reg sid-glob 'a*'
    _sess_run "$out" "$err" "$(_sess_json sid-glob abc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" 'abc'; then _rl_pass title-comparison-literal
    else _rl_fail title-comparison-literal "handle was treated as a glob"; fi

    _sess_reg sid-off buddy
    _sess_run "$out" "$err" "$(_sess_json sid-off Remember-while-hidden)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles" STATUSLINE_TOPIC=0
    if [ ! -s "$err" ] && [ "$(cat "$titles/sid-off")" = Remember-while-hidden ] && ! _has "$(head -1 "$out" | _strip_ansi)" Remember-while-hidden; then _rl_pass title-topic-off-still-remembers
    else _rl_fail title-topic-off-still-remembers "topic toggle changed storage/display policy"; fi
    _sess_reg sid-auto cc user
    _sess_run "$out" "$err" "$(_sess_json sid-auto cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles" STATUSLINE_SESSION_NAME=0
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && ! _has "$l1" '@cc' && _has "$l1" Original-auto-title; then _rl_pass title-hidden-handle-rename-detected
    else _rl_fail title-hidden-handle-rename-detected "hidden handle disabled rename detection: $l1"; fi

    # Files are untrusted too: strip controls and cap before duplicate checks.
    _sess_reg sid-cold cc user
    longtitle=$(printf '%045d' 0)
    printf 'sa\033fe%s\n' "$longtitle" >"$titles/sid-cold"
    _sess_run "$out" "$err" "$(_sess_json sid-cold cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" "safe${longtitle:0:36}" && ! _has "$l1" "safe${longtitle:0:37}"; then _rl_pass title-cache-sanitized-capped
    else _rl_fail title-cache-sanitized-capped "stored title not sanitized/capped: $l1"; fi
    printf 'CC\n' >"$titles/sid-cold"
    _sess_run "$out" "$err" "$(_sess_json sid-cold cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && ! _has "$l1" '│ CC'; then _rl_pass title-cached-duplicate-dropped
    else _rl_fail title-cached-duplicate-dropped "stored duplicate remains: $l1"; fi

    local sid badcache="$SCRATCH/bad-title-cache"
    for sid in '../escape' 'bad/sid' 'bad.sid' ''; do
        rm -rf "$badcache"
        _sess_run "$out" "$err" "$(_sess_json "$sid" Test-title)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$badcache"
        if [ ! -s "$err" ] && [ ! -e "$badcache" ]; then _rl_pass title-invalid-sid-no-path
        else _rl_fail title-invalid-sid-no-path "malformed id became a cache path"; fi
    done
    _sess_reg sid-change buddy
    _sess_run "$out" "$err" "$(_sess_json sid-change First-auto)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    _sess_run "$out" "$err" "$(_sess_json sid-change Latest-auto)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    if [ ! -s "$err" ] && [ "$(cat "$titles/sid-change")" = Latest-auto ]; then _rl_pass title-changed-updated
    else _rl_fail title-changed-updated "changed auto title was not remembered"; fi
    local failbin="$SCRATCH/title-failbin"
    mkdir -p "$failbin"
    printf '#!/bin/sh\nexit 1\n' >"$failbin/mv"; chmod +x "$failbin/mv"
    _sess_run "$out" "$err" "$(_sess_json sid-change Failed-auto)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles" PATH="$failbin:$PATH"
    if [ ! -s "$err" ] && [ "$(cat "$titles/sid-change")" = Latest-auto ] && ! compgen -G "$titles/.sid-change.*" >/dev/null; then _rl_pass title-atomic-failure
    else _rl_fail title-atomic-failure "failed publish changed cache or left a temp file"; fi
    _sess_reg sid-auto cc user
    _sess_run "$out" "$err" "$(_sess_json sid-auto cc)" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles" STATUSLINE_THEME=tokyo-night
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" '@cc' && _has "$l1" Original-auto-title; then _rl_pass title-renamed-segment-theme
    else _rl_fail title-renamed-segment-theme "segmented builder lost remembered description"; fi
    _sess_reg sid-no-transcript cc user
    local tr="$SCRATCH/title-transcript.jsonl" j
    printf '{"type":"system","aiTitle":"Forbidden-transcript-title"}\n' >"$tr"
    j=$(_sess_json sid-no-transcript cc | jq --arg tr "$tr" '.transcript_path=$tr')
    _sess_run "$out" "$err" "$j" CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_TITLE_CACHE="$titles"
    l1=$(head -1 "$out" | _strip_ansi)
    if [ ! -s "$err" ] && _has "$l1" '@cc' && ! _has "$l1" Forbidden-transcript-title && [ ! -e "$titles/sid-no-transcript" ]; then _rl_pass title-no-transcript-fallback
    else _rl_fail title-no-transcript-fallback "transcript was used to recover a description"; fi

    local mode
    mode=$(perl -e 'printf "%o", (stat($ARGV[0]))[2] & 0777' "$titles/sid-auto")
    if [ "$mode" = 600 ]; then _rl_pass title-cache-private; else _rl_fail title-cache-private "cache mode $mode"; fi

}

# ── Env-input hardening tests ──────────────────────────────────────────────
# Bash evaluates a variable's VALUE as an arithmetic expression and performs
# command substitution inside array subscripts while doing so, so any env value
# reaching $(( )) is an execution sink. These assert the charset gates hold:
# the payload must NOT run, the render must stay well-formed, and stderr must
# stay empty. The negative control (an ungated var) is what proves the probe
# itself works, so a gate that silently stopped being applied cannot read as a
# pass here.
env_hardening_tests() {
    printf '\n'
    printf 'env-input hardening tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local out err name marker lines
    local payload_dir="$SCRATCH/exec-probe"
    mkdir -p "$payload_dir"

    # Every env var that reaches arithmetic OR a numeric [ in statusline.sh.
    # Adding one to the script without adding it here is the regression this
    # list exists to catch. The last two reach a numeric [ rather than $(( )),
    # which cannot execute but does break the empty-stderr contract.
    local v
    for v in STATUSLINE_WIDTH STATUSLINE_GLYPH_MARGIN STATUSLINE_PHONE_COLS \
             CC_STATUSLINE_NOW COLUMNS \
             STATUSLINE_RL_AUTH_TTL STATUSLINE_RL_BACKOFF; do
        name="env-exec-$v"
        marker="$payload_dir/$v"
        out="$SCRATCH/env-$v.out"; err="$SCRATCH/env-$v.err"
        rm -f "$marker"
        ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
            | env "$v=PCT[\$(touch $marker)]" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/env-$v.cache" \
                  bash "$STATUSLINE" ) >"$out" 2>"$err"
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -e "$marker" ]; then
            _rl_fail "$name" "COMMAND EXECUTION: payload in \$$v ran (marker created)"
        elif [ -s "$err" ]; then
            _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then
            _rl_fail "$name" "expected 2 lines with a hostile \$$v, got $lines"
        else _rl_pass "$name"; fi
    done

    # GPT cache TTLs reach the same arithmetic sinks, but only inside a detected
    # GPT render with a valid fetched line and backoff marker.
    for v in STATUSLINE_GPT_AUTH_TTL STATUSLINE_GPT_BACKOFF; do
        name="env-exec-$v"; marker="$payload_dir/$v"
        out="$SCRATCH/env-$v.out"; err="$SCRATCH/env-$v.err"
        rm -f "$marker"
        printf '|||65|1700361000|604800|1699999990\n' >"$SCRATCH/env-gpt.cache"
        : >"$SCRATCH/env-gpt.cache.backoff"
        touch -t 202311010000 "$SCRATCH/env-gpt.cache.backoff" 2>/dev/null
        (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
            | env "$v=PCT[\$(touch $marker)]" STATUSLINE_GPT_LIMITS=1 \
                  CC_STATUSLINE_GPT_CACHE="$SCRATCH/env-gpt.cache" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/env-gpt-claude.cache" \
                  bash "$STATUSLINE") >"$out" 2>"$err"
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -e "$marker" ]; then
            _rl_fail "$name" "COMMAND EXECUTION: payload in \$$v ran (marker created)"
        elif [ -s "$err" ]; then
            _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then
            _rl_fail "$name" "expected 2 lines with a hostile \$$v, got $lines"
        else _rl_pass "$name"; fi
    done

    name="env-exec-STATUSLINE_GPT_CREDITS_TTL"
    marker="$payload_dir/STATUSLINE_GPT_CREDITS_TTL"
    out="$SCRATCH/env-STATUSLINE_GPT_CREDITS_TTL.out"; err="$SCRATCH/env-STATUSLINE_GPT_CREDITS_TTL.err"
    rm -f "$marker"
    printf '|||65|1700361000|604800|1699999990\n' >"$SCRATCH/env-credit-rate.cache"
    printf 'ok|2074808840|1699999990\n' >"$SCRATCH/env-credit.cache"
    (cd "$SCRATCH" && env "STATUSLINE_GPT_CREDITS_TTL=PCT[\$(touch $marker)]" \
        STATUSLINE_GPT_LIMITS=1 CC_STATUSLINE_GPT_CACHE="$SCRATCH/env-credit-rate.cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$SCRATCH/env-credit.cache" \
        CC_STATUSLINE_RL_CACHE="$SCRATCH/env-credit-claude.cache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    lines=$(wc -l <"$out" | tr -d ' ')
    if [ -e "$marker" ]; then
        _rl_fail "$name" "COMMAND EXECUTION: payload in \$STATUSLINE_GPT_CREDITS_TTL ran"
    elif [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$lines" -ne 2 ]; then _rl_fail "$name" "expected 2 lines, got $lines"
    else _rl_pass "$name"; fi

    # Negative control: the same payload in a variable the script feeds to
    # arithmetic WITHOUT a gate does execute. If this stops executing, the probe
    # is broken and every pass above is meaningless.
    name="env-exec-probe-is-live"
    marker="$payload_dir/control"
    rm -f "$marker"
    ( cd "$SCRATCH" && bash -c 'V=$1; : $((V)); exit 0' _ "PCT[\$(touch $marker)]" ) >/dev/null 2>&1
    if [ -e "$marker" ]; then _rl_pass "$name"
    else _rl_fail "$name" "probe did not execute in the ungated control; the exec tests above prove nothing"; fi

    # A non-numeric value must fall back to the default, not blank the render.
    # `STATUSLINE_WIDTH=abc` used to abort at TARGET=$(( )) under set -u and
    # emit a single empty line, i.e. no statusline at all.
    for v in STATUSLINE_WIDTH STATUSLINE_GLYPH_MARGIN CC_STATUSLINE_NOW \
             STATUSLINE_RL_AUTH_TTL STATUSLINE_RL_BACKOFF; do
        name="env-junk-$v"
        out="$SCRATCH/junk-$v.out"; err="$SCRATCH/junk-$v.err"
        # The two RL vars are only COMPARED when an authoritative (5-field,
        # fetch-stamped) cache exists and, for the backoff, a .backoff marker.
        # Without both, the branch never runs and the assertion cannot fail:
        # verified against the pre-fix script, where an unseeded run passes and
        # a seeded one reports "[: abc: integer expected".
        printf '90|1700018000|70|1700200000|1699999990\n' > "$SCRATCH/junk-$v.cache"
        : > "$SCRATCH/junk-$v.cache.backoff"
        # The marker's age is computed against the PINNED clock (2023-11-14), so
        # a marker created now yields a negative age and the `-ge 0` test
        # short-circuits before the junk value is ever compared. Backdate it.
        touch -t 202311010000 "$SCRATCH/junk-$v.cache.backoff" 2>/dev/null
        ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
            | env "$v=abc" CC_STATUSLINE_RL_CACHE="$SCRATCH/junk-$v.cache" \
                  bash "$STATUSLINE" ) >"$out" 2>"$err"
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then
            _rl_fail "$name" "junk \$$v produced $lines lines (expected 2, i.e. the default was used)"
        else _rl_pass "$name"; fi
    done

    for v in STATUSLINE_GPT_AUTH_TTL STATUSLINE_GPT_BACKOFF; do
        name="env-junk-$v"; out="$SCRATCH/junk-$v.out"; err="$SCRATCH/junk-$v.err"
        printf '|||65|1700361000|604800|1699999990\n' >"$SCRATCH/junk-gpt.cache"
        : >"$SCRATCH/junk-gpt.cache.backoff"
        touch -t 202311010000 "$SCRATCH/junk-gpt.cache.backoff" 2>/dev/null
        (cd "$SCRATCH" && _gpt_json gpt-5.6-sol \
            | env "$v=abc" STATUSLINE_GPT_LIMITS=1 \
                  CC_STATUSLINE_GPT_CACHE="$SCRATCH/junk-gpt.cache" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/junk-gpt-claude.cache" \
                  bash "$STATUSLINE") >"$out" 2>"$err"
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then
            _rl_fail "$name" "junk \$$v produced $lines lines (expected 2)"
        else _rl_pass "$name"; fi
    done

    name="env-junk-STATUSLINE_GPT_CREDITS_TTL"
    out="$SCRATCH/junk-STATUSLINE_GPT_CREDITS_TTL.out"; err="$SCRATCH/junk-STATUSLINE_GPT_CREDITS_TTL.err"
    printf '|||65|1700361000|604800|1699999990\n' >"$SCRATCH/junk-credit-rate.cache"
    printf 'ok|2074808840|1699999990\n' >"$SCRATCH/junk-credit.cache"
    (cd "$SCRATCH" && env STATUSLINE_GPT_CREDITS_TTL=abc STATUSLINE_GPT_LIMITS=1 \
        CC_STATUSLINE_GPT_CACHE="$SCRATCH/junk-credit-rate.cache" \
        CC_STATUSLINE_GPT_CREDITS_CACHE="$SCRATCH/junk-credit.cache" \
        CC_STATUSLINE_RL_CACHE="$SCRATCH/junk-credit-claude.cache" \
        bash "$STATUSLINE" <"$SCRATCH/gpt-transcript.json") >"$out" 2>"$err"
    lines=$(wc -l <"$out" | tr -d ' ')
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$lines" -ne 2 ]; then _rl_fail "$name" "junk credit TTL produced $lines lines"
    else _rl_pass "$name"; fi

    # A value too large for the shell's integer conversion must not reach a bare
    # `[`, and a zero-padded one must not be read as octal (060 is 60, not 48).
    name="env-columns-overflow"
    out="$SCRATCH/cols-of.out"; err="$SCRATCH/cols-of.err"
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env COLUMNS=99999999999999999999 \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/cols-of.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    else _rl_pass "$name"; fi

    # The value has to STRADDLE the threshold under the two readings or the
    # test cannot fail: 060 is 60 decimal / 48 octal and both select phone, so
    # it proves nothing. 070 is 70 decimal (SAFE_WIDTH 69 -> wide) and 56 octal
    # (SAFE_WIDTH 55 -> phone), so the layout is the discriminator.
    name="env-columns-zero-padded"
    out="$SCRATCH/cols-pad.out"; err="$SCRATCH/cols-pad.err"
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env COLUMNS=070 XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/cols-pad.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$(_rl_l2 "$out")" "Opus"; then
        _rl_fail "$name" "COLUMNS=070 was read as octal (56): layout flipped to phone"
    else _rl_pass "$name"; fi

    # The stdin JSON reaches the same arithmetic sinks as the environment does.
    # Narrower threat model (it needs control of what Claude Code sends, not
    # just the process env), identical mechanism: context_window_size lands in
    # CTX_SIZE=$(_gate_int ...) and total_duration_ms in
    # TOTAL_SEC=$((DURATION_MS / 1000)).
    local field
    for field in ctx dur; do
        name="json-exec-$field"
        marker="$payload_dir/json-$field"
        out="$SCRATCH/json-$field.out"; err="$SCRATCH/json-$field.err"
        rm -f "$marker"
        if [ "$field" = ctx ]; then
            printf '{"model":{"display_name":"O","id":"opus"},"cwd":"/home/test/rl",'  >"$SCRATCH/json-$field.json"
            printf '"context_window":{"remaining_percentage":50,'                     >>"$SCRATCH/json-$field.json"
            printf '"context_window_size":"PCT[$(touch %s)]"},'          "$marker"    >>"$SCRATCH/json-$field.json"
            printf '"cost":{"total_duration_ms":300000},"session_id":"j"}'            >>"$SCRATCH/json-$field.json"
        else
            printf '{"model":{"display_name":"O","id":"opus"},"cwd":"/home/test/rl",'  >"$SCRATCH/json-$field.json"
            printf '"context_window":{"remaining_percentage":50,'                     >>"$SCRATCH/json-$field.json"
            printf '"context_window_size":1000000},'                                  >>"$SCRATCH/json-$field.json"
            printf '"cost":{"total_duration_ms":"PCT[$(touch %s)]"},'     "$marker"    >>"$SCRATCH/json-$field.json"
            printf '"session_id":"j"}'                                                >>"$SCRATCH/json-$field.json"
        fi
        ( cd "$SCRATCH" && env CC_STATUSLINE_RL_CACHE="$SCRATCH/json-$field.cache" \
            bash "$STATUSLINE" <"$SCRATCH/json-$field.json" ) >"$out" 2>"$err"
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -e "$marker" ]; then
            _rl_fail "$name" "COMMAND EXECUTION: hostile stdin JSON ($field) ran"
        elif [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then _rl_fail "$name" "expected 2 lines, got $lines"
        else _rl_pass "$name"; fi
    done

    # A hostile layout-override file must not survive the case match.
    name="env-layout-file-hostile"
    out="$SCRATCH/layout-h.out"; err="$SCRATCH/layout-h.err"
    mkdir -p "$SCRATCH/xdg-hostile/cc-statusline"
    printf 'phoney; touch %s/layout-pwn\n' "$payload_dir" > "$SCRATCH/xdg-hostile/cc-statusline/layout"
    ( cd "$SCRATCH" && _rl_json 15 1700009660 2 1700361000 \
        | env XDG_CONFIG_HOME="$SCRATCH/xdg-hostile" COLUMNS=200 \
              CC_STATUSLINE_RL_CACHE="$SCRATCH/layout-h.cache" bash "$STATUSLINE" ) >"$out" 2>"$err"
    lines=$(wc -l <"$out" | tr -d ' ')
    if [ -e "$payload_dir/layout-pwn" ]; then
        _rl_fail "$name" "COMMAND EXECUTION: layout file contents ran"
    elif [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$lines" -ne 2 ]; then _rl_fail "$name" "expected 2 lines, got $lines"
    elif ! _has "$(_rl_l2 "$out")" "Opus"; then
        _rl_fail "$name" "unrecognized layout value was not ignored (expected the wide render)"
    else _rl_pass "$name"; fi
}

if [ ! -x "$STATUSLINE" ]; then
    printf 'error: %s is not executable\n' "$STATUSLINE" >&2
    exit 2
fi

# Effort source precedence. Claude Code sends the live level as stdin
# .effort.level and exports CLAUDE_EFFORT; both must beat settings.json, which
# only holds the saved default (a --effort launch flag never reaches it).
effort_tests() {
    printf '\n'
    printf 'effort level tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local home="$SCRATCH/effort-home" esc
    mkdir -p "$home/.claude"
    printf '{"effortLevel":"xhigh"}\n' > "$home/.claude/settings.json"
    esc="$(printf '\\')u001b"

    _eff_json() {  # _eff_json [effort-json-value]
        printf '{"model":{"display_name":"Claude Opus 5","id":"opus"},"cwd":"/home/test/eff",'
        printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000},'
        printf '"cost":{"total_duration_ms":300000},"session_id":"eff"'
        [ -n "${1:-}" ] && printf ',"effort":{"level":%s}' "$1"
        printf '}'
    }
    _eff_case() {  # _eff_case <name> <want> <stdin-json> <env...>
        local name="$1" want="$2" j="$3" out="$SCRATCH/eff.out" err="$SCRATCH/eff.err" l2
        shift 3
        ( cd "$SCRATCH" && printf '%s' "$j" \
            | env HOME="$home" XDG_CONFIG_HOME="$SCRATCH/xdg-empty" \
                  CC_STATUSLINE_RL_CACHE="$SCRATCH/eff.cache" "$@" \
                  bash "$STATUSLINE" ) >"$out" 2>"$err"
        l2=$(sed -n '2p' "$out" | _strip_ansi)
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif ! _has "$l2" "Claude Opus 5 · $want "; then _rl_fail "$name" "want effort $want: $l2"
        elif LC_ALL=C grep -q $'\033\\[[0-9;]*[^0-9;m]' "$out"; then _rl_fail "$name" "stray escape in output"
        else _rl_pass "$name"; fi
    }

    _eff_case effort-settings-fallback xhigh "$(_eff_json)"
    _eff_case effort-stdin-beats-settings low "$(_eff_json '"low"')"
    _eff_case effort-env-beats-settings max "$(_eff_json)" CLAUDE_EFFORT=max
    _eff_case effort-stdin-beats-env medium "$(_eff_json '"medium"')" CLAUDE_EFFORT=max
    _eff_case effort-stdin-escape-rejected high "$(_eff_json "\"hi${esc}[31mgh\"")" CLAUDE_EFFORT=high
    _eff_case effort-stdin-nonstring-ignored xhigh "$(_eff_json 3)"
    _eff_case effort-stdin-uppercase-ignored xhigh "$(_eff_json '"HIGH"')"
    _eff_case effort-env-malformed-ignored xhigh "$(_eff_json)" "CLAUDE_EFFORT=hi gh"
}

cache_timer_tests() {
    printf '\n'
    printf 'prompt-cache timer tests\n'
    printf '%s\n' "------------------------------------------------------------"

    # NOW is pinned to 1700000000 (CC_STATUSLINE_NOW above).
    local fire snow alert zap
    zap=$(printf '\xef\x83\xa7'); fire=$(printf '\xef\x81\xad'); alert=$(printf '\xf3\xb1\x97\x97'); snow=$(printf '\xef\x8b\x9c')

    _pc_json() {  # _pc_json [prompt_cache-json] [model-id] [transcript-path]
        printf '{"model":{"display_name":"Claude Opus 5","id":"%s"},"cwd":"/home/test/pc",' "${2:-opus}"
        printf '"context_window":{"remaining_percentage":50,"context_window_size":1000000,'
        printf '"current_usage":{"input_tokens":1000,"cache_creation_input_tokens":4000,"cache_read_input_tokens":95000}},'
        printf '"cost":{"total_duration_ms":300000},"session_id":"pc",'
        [ -n "${3:-}" ] && printf '"transcript_path":"%s",' "$3"
        printf '"rate_limits":{"five_hour":{"used_percentage":15,"resets_at":0},"seven_day":{"used_percentage":2,"resets_at":0}}'
        [ -n "${1:-}" ] && printf ',"prompt_cache":%s' "$1"
        printf '}'
    }
    # _pc_case <name> <want-substring|!unwanted|-> <stdin-json> <env...>
    # "-" asserts the timer is hidden: none of its three icons on line 2.
    # Width is checked against the case's own STATUSLINE_WIDTH when it sets one.
    _pc_case() {
        local name="$1" want="$2" j="$3" out="$SCRATCH/pc.out" err="$SCRATCH/pc.err" l2 cols max limit="$SAFE_WIDTH" a
        shift 3
        for a in "$@"; do case "$a" in STATUSLINE_WIDTH=*) limit="${a#STATUSLINE_WIDTH=}" ;; esac; done
        ( cd "$SCRATCH" && printf '%s' "$j" \
            | env -u STATUSLINE_CACHE_TIMER CC_STATUSLINE_RL_CACHE="$SCRATCH/pc.cache" "$@" \
                  bash "$STATUSLINE" ) >"$out" 2>"$err"
        l2=$(sed -n '2p' "$out" | _strip_ansi)
        max=0
        while IFS= read -r line; do
            cols=$(printf '%s' "$line" | vis_cols)
            [ "$cols" -gt "$max" ] && max=$cols
        done <"$out"
        if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
        elif [ "$(wc -l <"$out" | tr -d ' ')" -ne 2 ]; then _rl_fail "$name" "expected 2 lines"
        elif [ "$max" -gt "$limit" ]; then _rl_fail "$name" "line is $max cols (> $limit)"
        else
            case "$want" in
                -)  if _has "$l2" "$fire" || _has "$l2" "$alert" || _has "$l2" "$snow"; then
                        _rl_fail "$name" "timer should be hidden: $l2"; else _rl_pass "$name"; fi ;;
                !*) if _has "$l2" "${want#!}"; then _rl_fail "$name" "unexpected '${want#!}': $l2"; else _rl_pass "$name"; fi ;;
                *)  if _has "$l2" "$want"; then _rl_pass "$name"; else _rl_fail "$name" "want '$want': $l2"; fi ;;
            esac
        fi
    }

    local w='"caching_observed":true,"warm":true'
    _pc_case pc-warm-1h         "$fire 50m"      "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")"
    _pc_case pc-warm-rounds-up  "$fire 4m·5m"    "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000181}")"
    _pc_case pc-expiring-alert  "$alert 12m"     "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700000700}")"
    _pc_case pc-5m-tag          "$fire 4m·5m"    "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000240}")"
    _pc_case pc-last-minute     "$alert <1m·5m"  "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000040}")"
    _pc_case pc-1h-untagged     "!m·"            "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")"
    _pc_case pc-without-hitrate "!$zap"          "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")" STATUSLINE_CACHE=0
    _pc_case pc-with-hitrate    "$zap 95% $fire 50m" "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")" STATUSLINE_CACHE=1
    _pc_case pc-skew-capped     "$fire 60m"      "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1799999999}")"
    _pc_case pc-expired-clock   "$snow 184k"     "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1699999000,\"recache_tokens_if_cold\":184000}")"
    _pc_case pc-cold-millions   "$snow 1.2M"     "$(_pc_json '{"caching_observed":true,"warm":false,"expires_at":null,"recache_tokens_if_cold":1234567}')"
    _pc_case pc-cold-unknown    "$snow cold"     "$(_pc_json '{"caching_observed":true,"warm":false,"expires_at":null,"recache_tokens_if_cold":null}')"
    _pc_case pc-caching-off     "-"              "$(_pc_json '{"caching_observed":false,"warm":false}')"
    _pc_case pc-absent          "-"              "$(_pc_json)"
    _pc_case pc-toggle-off      "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")" STATUSLINE_CACHE_TIMER=0
    # warm=true with unusable timer data is unknown, not cold: hidden.
    _pc_case pc-garbage-warm    "-"              "$(_pc_json '{"caching_observed":true,"warm":"yes","ttl":"2h","expires_at":"soon","recache_tokens_if_cold":-5}')"
    _pc_case pc-warm-no-ttl     "-"              "$(_pc_json '{"caching_observed":true,"warm":true,"expires_at":1700003000}')"
    _pc_case pc-huge-numbers    "-"              "$(_pc_json '{"caching_observed":true,"warm":true,"ttl":"1h","expires_at":1e300,"recache_tokens_if_cold":1e300}')"
    _pc_case pc-cold-bad-count  "$snow cold"     "$(_pc_json '{"caching_observed":true,"warm":false,"recache_tokens_if_cold":1e300}')"
    # OpenAI-backed panes: Claude Code's TTL does not describe OpenAI's cache.
    # Hidden with or without STATUSLINE_GPT_LIMITS, by stdin id or transcript.
    _pc_case pc-gpt-stdin       "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}" gpt-6-sol)"
    _pc_case pc-gpt-limits-on   "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}" claude-ocx-native--gpt-6-sol)" STATUSLINE_GPT_LIMITS=1
    _pc_case pc-gpt-apikey      "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}" clodex:openai:gpt-6-sol)"
    printf '{"type":"assistant","message":{"model":"gpt-6-sol","content":[]}}\n' >"$SCRATCH/pc-gpt.transcript.jsonl"
    _pc_case pc-gpt-transcript  "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}" opus pc-gpt.transcript.jsonl)"
    printf '{"type":"assistant","message":{"model":"claude-sonnet-5","content":[]}}\n' >"$SCRATCH/pc-claude.transcript.jsonl"
    _pc_case pc-claude-transcript "$fire 50m"    "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}" opus pc-claude.transcript.jsonl)"
    # Phone layout drops cache and timer alike.
    _pc_case pc-phone-hidden    "-"              "$(_pc_json "{$w,\"ttl\":\"1h\",\"expires_at\":1700003000}")" STATUSLINE_LAYOUT=phone
    # Narrow line: the timer outranks the hit rate, so the hit rate is shed first
    # (the final-minute "<1m·5m" is the widest timer and the most urgent).
    _pc_case pc-narrow-keeps-timer "$alert <1m·5m" "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000040}")" STATUSLINE_CACHE=1 STATUSLINE_WIDTH=86
    _pc_case pc-narrow-drops-rate  "!$zap"       "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000040}")" STATUSLINE_CACHE=1 STATUSLINE_WIDTH=86
    # Narrower still: the timer no longer fits alone, but the hit rate does.
    _pc_case pc-narrow-hitrate-only "$zap 95%" "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000040}")" STATUSLINE_CACHE=1 STATUSLINE_WIDTH=83
    _pc_case pc-narrow-hitrate-only-2 "-"               "$(_pc_json "{$w,\"ttl\":\"5m\",\"expires_at\":1700000040}")" STATUSLINE_CACHE=1 STATUSLINE_WIDTH=83
}

# ── Peer-session tests ─────────────────────────────────────────────────────
# The right-aligned line-1 segment counts EVERY live session in the same repo
# (this one included; shown only when at least one other exists)
# from the session registry (CC_STATUSLINE_SESSIONS_DIR seam): ⚙ busy, ◷ shell,
# ○ idle, zero counts omitted. A throwaway repo with a linked worktree at an
# unrelated path proves "same repo" follows `git worktree list`, not the path.
# Live pids come from this harness ($$); a reaped background job supplies a
# pid that is certainly dead.
peer_tests() {
    printf '\n'
    printf 'peer-session tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local name out err l1 reg repo wt other dead w1 w2
    reg="$SCRATCH/peer-reg"
    # cd -P: git reports physical paths (macOS TMPDIR sits behind /var -> /private/var)
    repo="$(mkdir -p "$SCRATCH/peer-repo" && cd -P "$SCRATCH/peer-repo" && pwd)"
    wt="$(cd -P "$SCRATCH" && pwd)/peer-wt-elsewhere"
    other="$(mkdir -p "$SCRATCH/peer-other" && cd -P "$SCRATCH/peer-other" && pwd)"
    git -C "$repo" init -q 2>/dev/null
    git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init 2>/dev/null
    git -C "$repo" worktree add -q -b peer-wt "$wt" 2>/dev/null
    mkdir -p "$repo/sub"
    git -C "$other" init -q 2>/dev/null
    sleep 0 & dead=$!; wait "$dead" 2>/dev/null

    _peer_entry() {  # _peer_entry <file-id> <pid> <sessionId> <status> <cwd>
        printf '{"pid":%s,"sessionId":"%s","name":"p-%s","status":"%s","cwd":"%s"}\n' \
            "$2" "$3" "$1" "$4" "$5" > "$reg/$1.json"
    }
    _peer_run() {  # _peer_run <out> <err> <env...>
        local o="$1" e="$2"; shift 2
        ( cd "$repo" && printf '{"model":{"display_name":"Claude Opus 5","id":"opus"},"cwd":"%s","context_window":{"remaining_percentage":50,"context_window_size":1000000},"cost":{"total_duration_ms":300000},"session_id":"self-sid","session_name":"Peer topic"}' "$repo" \
            | env CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_RL_CACHE="$SCRATCH/peer.cache" "$@" \
                  bash "$STATUSLINE" ) >"$o" 2>"$e"
    }
    _peer_full_reg() {
        rm -rf "$reg"; mkdir -p "$reg"
        _peer_entry self  "$$"    self-sid busy  "$repo"         # this session: counted ⚙ (repo-wide view)
        _peer_entry busy  "$$"    sid-b    busy  "$repo"         # counted ⚙
        _peer_entry shell "$$"    sid-s    shell "$wt"           # linked worktree: counted ◷
        _peer_entry idle  "$$"    sid-i    idle  "$repo/sub"     # subdir: counted ○
        _peer_entry other "$$"    sid-o    busy  "$other"        # other repo: excluded
        _peer_entry dead  "$dead" sid-d    busy  "$repo"         # dead pid: excluded
        _peer_entry odd   "$$"    sid-u    weird "$repo"         # unknown status: ignored
        _peer_entry pref  "$$"    sid-p    busy  "${repo}-sibling" # path-prefix lookalike: excluded
        # Codex shim (session-peers): a Codex run, not a Claude session: excluded
        printf '{"pid":%s,"sessionId":"sid-c","name":"codex-x","status":"busy","cwd":"%s","entrypoint":"codex"}\n' \
            "$$" "$repo" > "$reg/codex.json"
    }

    # 1. Mixed registry -> self + one busy peer = ⚙2, one shell, one idle;
    #    every other entry filtered.
    name="peers-counts-and-filters"; out="$SCRATCH/pe1.out"; err="$SCRATCH/pe1.err"
    _peer_full_reg
    _peer_run "$out" "$err"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "[⚙2] ◷1 ○1"; then _rl_fail "$name" "expected '[⚙2] ◷1 ○1' on line 1: $l1"
    else _rl_pass "$name"; fi

    # 2. Both lines stay the same width and within budget with the segment placed.
    name="peers-width"
    w1=$(sed -n '1p' "$out" | vis_cols); w2=$(sed -n '2p' "$out" | vis_cols)
    if [ "$w1" -ne "$w2" ]; then _rl_fail "$name" "line widths differ: $w1 vs $w2"
    elif [ "$w1" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ]; then _rl_fail "$name" "width $w1 exceeds budget"
    else _rl_pass "$name"; fi

    # 3. Zero counts are omitted: only an idle peer -> "○1", no busy/shell glyph.
    name="peers-zero-counts-hidden"; out="$SCRATCH/pe3.out"; err="$SCRATCH/pe3.err"
    rm -rf "$reg"; mkdir -p "$reg"
    _peer_entry idle "$$" sid-i idle "$repo"
    _peer_run "$out" "$err"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "○1"; then _rl_fail "$name" "idle count missing: $l1"
    elif _has "$l1" "⚙" || _has "$l1" "◷"; then _rl_fail "$name" "zero count rendered: $l1"
    else _rl_pass "$name"; fi

    # 4. Only this session (and filtered entries) -> no segment at all: a solo
    #    session renders as before even though it would count itself.
    name="peers-none-no-segment"; out="$SCRATCH/pe4.out"; err="$SCRATCH/pe4.err"
    rm -rf "$reg"; mkdir -p "$reg"
    _peer_entry self  "$$"    self-sid busy "$repo"
    _peer_entry dead  "$dead" sid-d    busy "$repo"
    _peer_entry other "$$"    sid-o    idle "$other"
    _peer_run "$out" "$err"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "⚙" || _has "$l1" "◷" || _has "$l1" "○"; then _rl_fail "$name" "segment shown with no peers: $l1"
    else _rl_pass "$name"; fi

    # 5. STATUSLINE_PEERS=0 opts out.
    name="peers-opt-out"; out="$SCRATCH/pe5.out"; err="$SCRATCH/pe5.err"
    _peer_full_reg
    _peer_run "$out" "$err" STATUSLINE_PEERS=0
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif _has "$l1" "⚙" || _has "$l1" "◷" || _has "$l1" "○"; then _rl_fail "$name" "STATUSLINE_PEERS=0 still rendered: $l1"
    else _rl_pass "$name"; fi

    # 6. Peers follow the handle; only the update indicator remains right-aligned.
    name="peers-with-update-indicator"; out="$SCRATCH/pe6.out"; err="$SCRATCH/pe6.err"
    printf 'v99.0.0\n' > "$SCRATCH/peer-upd-cache"
    _peer_run "$out" "$err" CC_STATUSLINE_UPDATE_CACHE="$SCRATCH/peer-upd-cache"
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    w1=$(sed -n '1p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif ! _has "$l1" "@p-self [⚙2] ◷1 ○1 │ Peer topic" || ! _has "$l1" "⇡ 99.0.0"; then _rl_fail "$name" "expected peers after handle, update at right: $l1"
    elif [ "$w1" -gt "$((SAFE_WIDTH + WIDTH_SLOP))" ]; then _rl_fail "$name" "width $w1 exceeds budget"
    else _rl_pass "$name"; fi

    # 7. Narrow viewport: the segment is dropped, never truncated, and the
    #    line still fits.
    name="peers-narrow-dropped-not-cut"; out="$SCRATCH/pe7.out"; err="$SCRATCH/pe7.err"
    _peer_run "$out" "$err" STATUSLINE_WIDTH=40
    l1=$(sed -n '1p' "$out" | _strip_ansi)
    w1=$(sed -n '1p' "$out" | vis_cols)
    if [ -s "$err" ]; then _rl_fail "$name" "non-empty stderr: $(head -1 "$err")"
    elif [ "$w1" -gt 40 ]; then _rl_fail "$name" "width $w1 exceeds 40"
    elif { _has "$l1" "⚙" || _has "$l1" "○"; } && ! _has "$l1" "[⚙2] ◷1 ○1"; then _rl_fail "$name" "segment partially rendered: $l1"
    else _rl_pass "$name"; fi

    name="peers-lead-without-handle"; out="$SCRATCH/pe8.out"; err="$SCRATCH/pe8.err"
    _peer_run "$out" "$err" STATUSLINE_SESSION_NAME=0
    l1=$(head -1 "$out" | _strip_ansi)
    if [ -s "$err" ] || ! _has "$l1" "[⚙2] ◷1 ○1 │ Peer topic"; then _rl_fail "$name" "counts did not lead the topic: $l1"
    else _rl_pass "$name"; fi

    name="peers-drop-before-branch"; out="$SCRATCH/pe9.out"; err="$SCRATCH/pe9.err"
    # Make line 1 overflow while leaving enough room for the intact branch
    # once peers drop. The branch is more essential than the session counts.
    git -C "$repo" branch branch-stays-whole
    local original_branch peer_drop_width
    original_branch=$(git -C "$repo" symbolic-ref HEAD)
    git -C "$repo" symbolic-ref HEAD refs/heads/branch-stays-whole
    _peer_run "$out" "$err" STATUSLINE_WIDTH=200 STATUSLINE_LAYOUT=wide STATUSLINE_PEERS=0
    peer_drop_width=$(( $(head -1 "$out" | vis_cols) + 3 ))
    _peer_run "$out" "$err" STATUSLINE_WIDTH="$peer_drop_width" STATUSLINE_LAYOUT=wide
    l1=$(head -1 "$out" | _strip_ansi)
    if [ -s "$err" ] || _has "$l1" "⚙" || ! _has "$l1" "branch-stays-whole"; then _rl_fail "$name" "counts should drop before branch trimming: $l1"
    else _rl_pass "$name"; fi
    git -C "$repo" symbolic-ref HEAD "$original_branch"

    name="peers-phone-after-branch"; out="$SCRATCH/pe10.out"; err="$SCRATCH/pe10.err"
    _peer_run "$out" "$err" COLUMNS=90 STATUSLINE_LAYOUT=phone
    l1=$(head -1 "$out" | _strip_ansi)
    if [ -s "$err" ] || ! [[ "$l1" = *"${original_branch##*/}"*"[⚙2] ◷1 ○1"* ]] || _has "$l1" "@p-self"; then _rl_fail "$name" "phone counts should follow branch: $l1"
    else _rl_pass "$name"; fi

    name="peers-phone-drop-first"; out="$SCRATCH/pe11.out"; err="$SCRATCH/pe11.err"
    _peer_run "$out" "$err" COLUMNS=30
    l1=$(head -1 "$out" | _strip_ansi)
    if [ -s "$err" ] || _has "$l1" "⚙" || ! _has "$l1" "peer-repo"; then _rl_fail "$name" "phone counts should drop before directory trimming: $l1"
    else _rl_pass "$name"; fi

    git -C "$repo" worktree remove --force "$wt" 2>/dev/null || true

    # ── "?" state: an idle session whose last reply asked something. The
    #    transcript is found by session id under CC_STATUSLINE_PROJECTS_DIR.
    local proj ask_txt done_txt ask_tool
    proj="$SCRATCH/peer-projects"
    ask_txt='{"type":"assistant","message":{"content":[{"type":"text","text":"Done the first part.\n\nShall I **continue?**"}]}}'
    done_txt='{"type":"assistant","message":{"content":[{"type":"text","text":"Is it fixed? Yes.\n\nAll tests pass."}]}}'
    ask_tool='{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion","input":{}}]}}'
    _peer_tr() {  # _peer_tr <sessionId> <transcript-line>
        mkdir -p "$proj/-some-project"
        printf '%s\n' "$2" > "$proj/-some-project/$1.jsonl"
    }
    _ask_case() {  # _ask_case <name> <expect> <reject-or-empty>
        local n="$1" want="$2" reject="$3"
        out="$SCRATCH/$n.out"; err="$SCRATCH/$n.err"
        _peer_run "$out" "$err" CC_STATUSLINE_PROJECTS_DIR="$proj"
        raw=$(sed -n '1p' "$out"); l1=$(printf '%s' "$raw" | _strip_ansi)
        if [ -s "$err" ]; then _rl_fail "$n" "non-empty stderr: $(head -1 "$err")"
        elif ! _has "$l1" "$want"; then _rl_fail "$n" "expected '$want': $l1"
        elif [ -n "$reject" ] && _has "$l1" "$reject"; then _rl_fail "$n" "unexpected '$reject': $l1"
        else _rl_pass "$n"; fi
    }
    local raw
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry q    "$$" sid-q    idle "$repo"
    _peer_entry d    "$$" sid-d2   idle "$repo"
    _peer_tr sid-q  "$ask_txt"
    _peer_tr sid-d2 "$done_txt"
    _ask_case peers-ask-question-mark "[⚙1] ?1 ○1" ""
    # The "?" chip is drawn in reverse video
    if _has "$raw" $'\e[7m'; then _rl_pass peers-ask-reverse-video
    else _rl_fail peers-ask-reverse-video "no SGR 7 on the ? chip"; fi

    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry q    "$$" sid-q    idle "$repo"
    _peer_tr sid-q "$ask_tool"
    _ask_case peers-ask-tool "?1" "○"

    # This session never counts itself as "?" (you are looking at it): ○ instead,
    # and the idle count it joined is bracketed so the idle session stands out
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    _peer_entry self "$$" self-sid idle "$repo"
    _peer_entry b    "$$" sid-b    busy "$repo"
    _peer_tr self-sid "$ask_txt"
    _ask_case peers-ask-not-self "⚙1 [○1]" "?"   # and bracketed: this session is idle

    # No transcript, or a session id that tries to walk out of the folder -> ○
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry n    "$$" sid-none idle "$repo"
    _peer_entry e    "$$" '../evil' idle "$repo"
    mkdir -p "$proj"; printf '%s\n' "$ask_txt" > "$SCRATCH/evil.jsonl"
    _ask_case peers-ask-missing-or-unsafe "[⚙1] ○2" "?"

    # Answered and cancelled question prompts both get a tool_result, so they
    # no longer count as "?" (cancelled: followed by a tool call, no text).
    local q_use q_res
    q_use='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu1","name":"AskUserQuestion","input":{}}]}}'
    q_res='{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"x"}]}}'
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry a    "$$" sid-ans  idle "$repo"
    _peer_entry c    "$$" sid-can  idle "$repo"
    _peer_tr sid-ans "$q_use"$'\n'"$q_res"$'\n''{"type":"assistant","message":{"content":[{"type":"text","text":"Got it, proceeding."}]}}'
    _peer_tr sid-can "$q_use"$'\n'"$q_res"$'\n''{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu2","name":"Bash","input":{}}]}}'
    _ask_case peers-ask-answered-or-cancelled "[⚙1] ○2" "?"

    # A malformed registry file must not hide the valid sessions after it, and
    # a pid of 0 (kill -0 0 probes our own process group) never counts.
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    printf '{"pid":' > "$reg/0000-broken.json"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry z    0    sid-zero busy "$repo"
    _peer_entry i    "$$" sid-i    idle "$repo"
    _ask_case peers-malformed-and-pid0 "[⚙1] ○1" "⚙2"

    # A peer whose registry cwd reaches the repo through a symlink still counts.
    rm -rf "$reg" "$proj"; mkdir -p "$reg"
    ln -s "$repo" "$SCRATCH/peer-repo-link"
    _peer_entry self "$$" self-sid busy "$repo"
    _peer_entry l    "$$" sid-l    busy "$SCRATCH/peer-repo-link/sub"
    _ask_case peers-symlinked-cwd "[⚙2]" ""
}

# ── GPT context-hold tests ─────────────────────────────────────────────────
# A GPT session observed sending 21%, then one all-zero context_window (four
# current_usage counters and both totals 0, used 0 / remaining 100), then 21%
# again. That exact shape re-shows the last proven snapshot in dim gray; every
# reset or mismatch must fall back to the native value and drop the snapshot.
# A positive frame is only stored when the transcript holds the matching
# assistant usage after its last compact boundary, so most cases append that
# entry (_ctx_asst) before rendering the frame.
_ctx_counters() {  # shape -> "input cache_creation cache_read"
    case "$1" in
        pos21) printf '1000 0 180000' ;;
        pos21b) printf '900 0 181000' ;;
        pos22) printf '1500 0 190000' ;;
        pos10) printf '2000 0 85000' ;;
        low0)  printf '1 0 0' ;;
    esac
}
_ctx_json() {  # sid model transcript window shape
    local cw i c r p=${5#pos}
    p=${p%b}
    read -r i c r <<<"$(_ctx_counters "$5")"
    case "$5" in
        pos21|pos21b|pos22|pos10)
            cw="\"used_percentage\":$p,\"remaining_percentage\":$((100 - p)),\"total_input_tokens\":$((i + c + r)),\"total_output_tokens\":50,\"current_usage\":{\"input_tokens\":$i,\"output_tokens\":50,\"cache_creation_input_tokens\":$c,\"cache_read_input_tokens\":$r}" ;;
        low0)  cw='"used_percentage":0,"remaining_percentage":100,"total_input_tokens":1,"total_output_tokens":1,"current_usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}' ;;
        zero)  cw='"used_percentage":0,"remaining_percentage":100,"total_input_tokens":0,"total_output_tokens":0,"current_usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}' ;;
        zero-totals) cw='"used_percentage":0,"remaining_percentage":100,"total_input_tokens":5,"total_output_tokens":0,"current_usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}' ;;
        zero-partial) cw='"used_percentage":0,"remaining_percentage":100,"total_input_tokens":0,"total_output_tokens":0,"current_usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0}' ;;
        null)  cw='"used_percentage":null,"remaining_percentage":null,"total_input_tokens":0,"total_output_tokens":0,"current_usage":null' ;;
    esac
    printf '{"model":{"display_name":"GPT 6.1 Sol","id":"%s"},"cwd":"/home/test/ctx",' "$2"
    printf '"session_id":"%s","transcript_path":"%s"' "$1" "$3"
    if [ "$5" = "absent" ]; then printf '}'
    else printf ',"context_window":{"context_window_size":%s,%s}}' "$4" "$cw"; fi
}
_ctx_asst() {  # transcript model shape: append that response's assistant entry
    local i c r
    read -r i c r <<<"$(_ctx_counters "$3")"
    printf '{"type":"assistant","uuid":"a-%s","message":{"model":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":50}}}\n' \
        "$3" "$2" "$i" "$c" "$r" >>"$1"
}
_ctx_boundary() {  # transcript uuid
    printf '{"type":"system","subtype":"compact_boundary","uuid":"%s","compactMetadata":{"trigger":"manual","preTokens":181000}}\n' "$2" >>"$1"
}

context_hold_tests() {
    printf '\n'
    printf 'GPT context-hold tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local dim=$'\033[38;2;80;80;80m' sage=$'\033[38;2;150;210;150m'
    local d="$SCRATCH/ctxhold" snap tr out err raw l2 w lines mode state uid i
    local U1=11111111-2222-4333-8444-555555555555 U2=99999999-8888-4777-8666-555555555555
    mkdir -p "$d"
    out="$d/out"; err="$d/err"

    _ctx_run() {  # <json> [env...]: one render with the case's snapshot seam
        local json="$1"; shift
        ( cd "$SCRATCH" && printf '%s' "$json" \
            | env CC_STATUSLINE_CTX_CACHE="$snap" CC_STATUSLINE_RL_CACHE="$d/rl.cache" "$@" \
                  bash "$STATUSLINE" ) >"$out" 2>"$err"
    }
    # _ctx_expect <name> <pct> <stale 0|1> [snapshot: present|absent|-]
    # Checks exit shape, stderr, both widths, the percentage, and whether it is
    # drawn in the dim stale gray (percentage and, when filled, the bar).
    _ctx_expect() {
        local nm="$1" pct="$2" stale="$3" want_snap="${4:--}" reason="" ln
        raw=$(sed -n '2p' "$out"); l2=$(printf '%s' "$raw" | _strip_ansi)
        lines=$(wc -l <"$out" | tr -d ' ')
        if [ -s "$err" ]; then reason="non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then reason="expected 2 lines, got $lines"
        fi
        if [ -z "$reason" ]; then
            for ln in 1 2; do
                w=$(sed -n "${ln}p" "$out" | vis_cols)
                [ "$w" -le "$((SAFE_WIDTH + WIDTH_SLOP))" ] || reason="line $ln is $w cols"
            done
        fi
        if [ -z "$reason" ]; then
            if ! _has "$l2" "${pct}%"; then reason="expected ${pct}% on line 2: $l2"
            elif [ "$stale" = "1" ] && ! _has "$raw" "${dim}${pct}%"; then reason="expected dim ${pct}%"
            elif [ "$stale" = "0" ] && _has "$raw" "${dim}${pct}%"; then reason="unexpected dim ${pct}%"
            elif [ "$stale" = "1" ] && [ "$pct" != "0" ] && ! _has "$l2" "ctx ${pct}%" \
                && _has "$raw" "▰" && ! _has "$raw" "${dim}▰"; then reason="stale bar not dim"
            elif [ "$stale" = "0" ] && _has "$raw" "${dim}▰"; then reason="fresh bar drawn dim"
            fi
        fi
        if [ -z "$reason" ]; then
            case "$want_snap" in
                present) [ -f "$snap" ] || reason="snapshot missing" ;;
                absent)  [ ! -e "$snap" ] || reason="snapshot not removed: $(head -c 200 "$snap")" ;;
            esac
        fi
        if [ -z "$reason" ]; then _rl_pass "$nm"; else _rl_fail "$nm" "$reason"; fi
    }
    # Fresh case: a one-line transcript and an empty snapshot path.
    _ctx_case() {
        snap="$d/$1.snap"; tr="$d/$1.jsonl"
        rm -f "$snap"
        printf '{"type":"user","message":{"content":"hi"}}\n' >"$tr"
    }
    # Append the response's transcript entry, then render its frame.
    _ctx_pos() {  # sid model window shape [env...]
        local sid="$1" m="$2" win="$3" shape="$4"; shift 4
        _ctx_asst "$tr" "$m" "$shape"
        _ctx_run "$(_ctx_json "$sid" "$m" "$tr" "$win" "$shape")" "$@"
    }
    local M=gpt-6.1-sol S=ctx-sess-1 W=872000

    # 1. The captured sequence: 21 -> all-zero -> 21. The zero render holds 21
    #    in dim gray and leaves the snapshot alone; the next 21 is fresh again.
    _ctx_case capture
    _ctx_pos $S $M $W pos21; _ctx_expect ctx-capture-first 21 0 present
    if [ "$(cut -d'|' -f1-8 "$snap")" = "v3|$S|$M|$M|$W|21|1000.0.180000|none" ] && [ "$(cut -d'|' -f13- "$snap")" = "$tr" ]; then
        _rl_pass ctx-capture-snapshot-keys
    else _rl_fail ctx-capture-snapshot-keys "unexpected snapshot: $(cat "$snap")"; fi
    mode=$(ls -l "$snap" | cut -c1-10)
    if [ "$mode" = "-rw-------" ]; then _rl_pass ctx-capture-snapshot-mode
    else _rl_fail ctx-capture-snapshot-mode "snapshot mode $mode"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-capture-zero-held 21 1 present
    # A held value has no live counters, so the token pair stays hidden.
    if ! _has "$l2" "/872k"; then _rl_pass ctx-capture-zero-no-pair
    else _rl_fail ctx-capture-zero-no-pair "held render showed a token pair: $l2"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)"; _ctx_expect ctx-capture-recovered 21 0 present
    if _has "$l2" "21% · 181k/872k"; then _rl_pass ctx-capture-recovered-pair
    else _rl_fail ctx-capture-recovered-pair "live token pair missing: $l2"; fi
    if _has "$raw" "${sage}21%"; then _rl_pass ctx-capture-recovered-color
    else _rl_fail ctx-capture-recovered-color "21% not in its normal color"; fi
    # Ordinary appended lines, including a parseable message that merely
    # mentions the marker text, keep the hold.
    printf '{"type":"user","message":{"content":"what is \\"subtype\\":\\"compact_boundary\\"?"}}\n' >>"$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-hold-after-append 21 1 present
    # Routed GPT spellings: the transcript records the served id, stdin may
    # carry the routed or [1m] form; either matches the provenance check.
    for i in 'gpt-6.1-sol[1m]' claude-ocx-native--gpt-6.1-sol clodex:openai-oauth:gpt-6.1-sol; do
        _ctx_case routed
        _ctx_asst "$tr" $M pos21
        _ctx_run "$(_ctx_json $S "$i" "$tr" $W pos21)"
        _ctx_run "$(_ctx_json $S "$i" "$tr" $W zero)"; _ctx_expect "ctx-hold-id-$i" 21 1 present
    done

    # 2. Phone layout (ctx fallback and with rate limits) and viewports that
    #    shed ctx entirely: the held value is dim wherever it is shown.
    _ctx_case phone
    _ctx_pos $S $M $W pos21
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)" COLUMNS=46; _ctx_expect ctx-phone-held 21 1 present
    if _has "$l2" "ctx 21%"; then _rl_pass ctx-phone-ctx-seg
    else _rl_fail ctx-phone-ctx-seg "phone ctx segment missing: $l2"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)" STATUSLINE_LAYOUT=phone STATUSLINE_GPT_LIMITS=1 \
        CC_STATUSLINE_GPT_CACHE="$d/gpt.cache" STATUSLINE_GPT_FETCH=0 COLUMNS=60
    _ctx_expect ctx-phone-gpt-limits 21 1 present
    for w in 30 24 20; do
        _ctx_run "$(_ctx_json $S $M "$tr" $W zero)" COLUMNS=$w
        lines=$(wc -l <"$out" | tr -d ' '); l2=$(sed -n 2p "$out" | _strip_ansi)
        raw=$(sed -n 2p "$out")
        if [ -s "$err" ] || [ "$lines" -ne 2 ] \
            || [ "$(sed -n 1p "$out" | vis_cols)" -gt "$((w - 1))" ] \
            || [ "$(sed -n 2p "$out" | vis_cols)" -gt "$((w - 1))" ]; then
            _rl_fail "ctx-phone-cols-$w" "bad render at COLUMNS=$w: $l2"
        elif _has "$l2" "21%" && ! _has "$raw" "${dim}21%"; then
            _rl_fail "ctx-phone-cols-$w" "held value shown but not dim: $l2"
        else _rl_pass "ctx-phone-cols-$w"; fi
    done

    # 3. Genuine decreases, including a real 0% with positive input, are shown
    #    natively and become the new snapshot.
    _ctx_case decrease
    _ctx_pos $S $M $W pos21
    _ctx_pos $S $M $W pos10; _ctx_expect ctx-decrease-shown 10 0 present
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-decrease-held 10 1 present
    _ctx_pos $S $M $W low0; _ctx_expect ctx-real-zero-shown 0 0 present
    if [ "$(cut -d'|' -f6 "$snap")" = "0" ]; then _rl_pass ctx-real-zero-snapshot
    else _rl_fail ctx-real-zero-snapshot "snapshot not updated to 0: $(cat "$snap")"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-real-zero-held 0 1 present
    # A new value the transcript does not show yet cannot be proven, and the
    # older snapshot is no longer the last value: dropped, not held.
    _ctx_case unproven
    _ctx_pos $S $M $W pos21
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos10)"; _ctx_expect ctx-unproven-shown 10 0 absent
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-unproven-zero 0 0 absent
    # Provenance needs the matching model too.
    _ctx_case wrong-model-entry
    _ctx_asst "$tr" gpt-5.6-sol pos21
    _ctx_asst "$tr" $M pos10
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)"; _ctx_expect ctx-provenance-model 21 0 absent

    # 4. Fresh session (no snapshot): all-zero renders natively, writes nothing.
    _ctx_case fresh
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-fresh-native 0 0 absent

    # 5. Null and absent usage reset the snapshot.
    for i in null absent; do
        _ctx_case "reset-$i"
        _ctx_pos $S $M $W pos21
        _ctx_run "$(_ctx_json $S $M "$tr" $W "$i")"; _ctx_expect "ctx-reset-$i" 0 0 absent
        _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect "ctx-reset-$i-then-zero" 0 0 absent
    done
    # Near-miss zero shapes are not the observed payload: native, and reset.
    for i in zero-totals zero-partial; do
        _ctx_case "$i"
        _ctx_pos $S $M $W pos21
        _ctx_run "$(_ctx_json $S $M "$tr" $W "$i")"; _ctx_expect "ctx-$i-native" 0 0 absent
    done

    # 6. Key mismatches invalidate: effective model, raw model (a /model switch
    #    the transcript has not caught up with), provider, transcript path,
    #    window, session id. W1 -> W2 zero -> W1 zero must not resurrect W1.
    _ctx_case key-model
    _ctx_pos $S $M $W pos21
    _ctx_asst "$tr" gpt-5.6-sol pos21
    _ctx_run "$(_ctx_json $S gpt-5.6-sol "$tr" $W zero)"; _ctx_expect ctx-key-model 0 0 absent
    _ctx_case key-raw-model
    _ctx_pos $S $M $W pos21
    _ctx_run "$(_ctx_json $S gpt-5.6-sol "$tr" $W zero)"; _ctx_expect ctx-key-raw-model 0 0 absent
    _ctx_case key-provider
    _ctx_pos $S $M $W pos21
    _ctx_asst "$tr" claude-opus-4-8 pos10
    _ctx_run "$(_ctx_json $S claude-opus-4-8 "$tr" $W zero)"; _ctx_expect ctx-key-provider 0 0 absent
    _ctx_case key-path
    _ctx_pos $S $M $W pos21
    cp "$tr" "$d/key-path-other.jsonl"
    _ctx_run "$(_ctx_json $S $M "$d/key-path-other.jsonl" $W zero)"; _ctx_expect ctx-key-path 0 0 absent
    _ctx_case key-window
    _ctx_pos $S $M $W pos21
    _ctx_run "$(_ctx_json $S $M "$tr" 1000000 zero)"; _ctx_expect ctx-key-window 0 0 absent
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-key-window-back 0 0 absent
    # A window that is not a bounded positive integer is defaulted later, so it
    # must not match a warm snapshot that happens to hold the default.
    for i in 200000.5 1e16 '"200000"' 0 -5; do
        _ctx_case "bad-window"
        _ctx_pos $S $M 200000 pos21
        _ctx_run "$(_ctx_json $S $M "$tr" "$i" zero)"; _ctx_expect "ctx-bad-window-$i" 0 0 absent
    done
    # Malformed positive frames (unchanged percentage, so no re-proof would
    # otherwise run) render natively and invalidate the snapshot.
    local bad n=0
    for bad in '"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":-5' \
               '"input_tokens":1000,"cache_read_input_tokens":180000' \
               '"input_tokens":1000.5,"cache_creation_input_tokens":0,"cache_read_input_tokens":180000' \
               '"input_tokens":"1000","cache_creation_input_tokens":0,"cache_read_input_tokens":180000' \
               '"input_tokens":1e16,"cache_creation_input_tokens":0,"cache_read_input_tokens":180000'; do
        n=$((n + 1)); _ctx_case malformed-positive
        _ctx_pos $S $M $W pos21
        _ctx_run "{\"model\":{\"display_name\":\"GPT 6.1 Sol\",\"id\":\"$M\"},\"cwd\":\"/home/test/ctx\",\"session_id\":\"$S\",\"transcript_path\":\"$tr\",\"context_window\":{\"context_window_size\":$W,\"used_percentage\":21,\"remaining_percentage\":79,\"total_input_tokens\":181000,\"total_output_tokens\":50,\"current_usage\":{$bad,\"output_tokens\":50}}}"
        _ctx_expect "ctx-malformed-positive-$n" 21 0 absent
        _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect "ctx-malformed-positive-$n-then-zero" 0 0 absent
    done
    _ctx_case key-session
    _ctx_pos $S $M $W pos21
    _ctx_run "$(_ctx_json ctx-sess-2 $M "$tr" $W zero)"; _ctx_expect ctx-key-session 0 0 absent
    # Default (non-seam) path: one file per session id in the runtime dir, so a
    # new session id (as after /clear) never sees the old snapshot.
    state="$d/state"; mkdir -p "$state"; uid=$(id -u)
    _ctx_case key-session-default
    _ctx_pos $S $M $W pos21 XDG_RUNTIME_DIR="$state" CC_STATUSLINE_CTX_CACHE=
    if [ -f "$state/cc-statusline-$uid/ctx-last-$S" ]; then _rl_pass ctx-default-path
    else _rl_fail ctx-default-path "no snapshot under the runtime dir"; fi
    _ctx_run "$(_ctx_json ctx-sess-2 $M "$tr" $W zero)" XDG_RUNTIME_DIR="$state" CC_STATUSLINE_CTX_CACHE=
    _ctx_expect ctx-default-new-session 0 0
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)" XDG_RUNTIME_DIR="$state" CC_STATUSLINE_CTX_CACHE=
    _ctx_expect ctx-default-same-session 21 1

    # 7. Compact epochs. A boundary with a new uuid after the snapshot cancels
    #    the hold; a value proven after a boundary is tagged with it and holds.
    _ctx_case compact
    _ctx_pos $S $M $W pos21
    _ctx_boundary "$tr" $U2
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-compact-boundary 0 0 absent
    _ctx_case compact-then-new
    _ctx_boundary "$tr" $U1
    _ctx_asst "$tr" $M pos21
    _ctx_boundary "$tr" $U2
    _ctx_pos $S $M $W pos10; _ctx_expect ctx-post-compact-seed 10 0 present
    if [ "$(cut -d'|' -f8 "$snap")" = "$U2" ]; then _rl_pass ctx-post-compact-epoch
    else _rl_fail ctx-post-compact-epoch "epoch not the latest uuid: $(cat "$snap")"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-post-compact-held 10 1 present
    # The race: a pre-compaction frame (its usage is before the boundary)
    # arrives after the boundary was written. Cold: never seeded.
    _ctx_case race-cold
    _ctx_asst "$tr" $M pos21
    _ctx_boundary "$tr" $U2
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)"; _ctx_expect ctx-race-cold-seed 21 0 absent
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-race-cold-zero 0 0 absent
    # Warm, new value: the old-epoch snapshot is invalidated, not refreshed.
    _ctx_case race-warm
    _ctx_pos $S $M $W pos21
    _ctx_asst "$tr" $M pos22
    _ctx_boundary "$tr" $U2
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos22)"; _ctx_expect ctx-race-warm-seed 22 0 absent
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-race-warm-zero 0 0 absent
    # Warm, same value (no re-proof): the hold pass sees the new epoch.
    _ctx_case race-warm-same
    _ctx_pos $S $M $W pos21
    _ctx_boundary "$tr" $U2
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)"; _ctx_expect ctx-race-same-seed 21 0 present
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-race-same-zero 0 0 absent
    # A genuine post-compaction reading at the SAME percentage (new counters,
    # matching entry after the boundary) re-proves and moves to the new epoch.
    _ctx_case post-compact-same-pct
    _ctx_pos $S $M $W pos21
    _ctx_boundary "$tr" $U2
    _ctx_pos $S $M $W pos21b; _ctx_expect ctx-post-compact-same-pct 21 0 present
    if [ "$(cut -d'|' -f7-8 "$snap")" = "900.0.181000|$U2" ]; then _rl_pass ctx-post-compact-same-pct-epoch
    else _rl_fail ctx-post-compact-same-pct-epoch "not re-proven: $(cat "$snap")"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-post-compact-same-pct-held 21 1 present
    # Unknown evidence: malformed boundary candidate, boundary uuid not a
    # uuid, unterminated tail. Each declines the hold.
    _ctx_case compact-malformed
    _ctx_pos $S $M $W pos21
    printf '{"type":"system","subtype":"compact_boundary",\n' >>"$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-compact-malformed 0 0 absent
    _ctx_case compact-bad-uuid
    _ctx_pos $S $M $W pos21
    _ctx_boundary "$tr" not-a-uuid
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-compact-bad-uuid 0 0 absent
    _ctx_case unterminated
    _ctx_pos $S $M $W pos21
    printf '{"type":"system","subtype":"compact_bou' >>"$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-unterminated-tail 0 0 absent
    _ctx_case unterminated-write
    _ctx_asst "$tr" $M pos21
    printf '{"type":"user"' >>"$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)"; _ctx_expect ctx-no-snapshot-mid-line 21 0 absent

    # 8. File replacement, truncation, an edit inside the checked 4 KB tail,
    #    removal, and a directory in its place all cancel the hold.
    _ctx_case replaced
    _ctx_pos $S $M $W pos21
    cp "$tr" "$tr.new" && mv -f "$tr.new" "$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-replaced 0 0 absent
    _ctx_case truncated
    _ctx_pos $S $M $W pos21
    head -1 "$tr" >"$d/trunc.tmp" && cat "$d/trunc.tmp" >"$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-truncated 0 0 absent
    _ctx_case rewritten
    _ctx_pos $S $M $W pos21
    perl -pi -e 's/"hi"/"HI"/' "$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-rewritten 0 0 absent
    _ctx_case removed
    _ctx_pos $S $M $W pos21
    rm -f "$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-transcript-missing 0 0 absent
    _ctx_case directory
    _ctx_pos $S $M $W pos21
    rm -f "$tr"; mkdir "$tr"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-transcript-directory 0 0 absent
    rmdir "$tr"

    # 9. Corrupt or out-of-range snapshots never hold and are removed.
    for i in garbage pct pct-08 pct-009 bad-md5 old-version bad-epoch bad-usage; do
        _ctx_case "corrupt-$i"
        _ctx_pos $S $M $W pos21
        case "$i" in
            garbage) printf 'not a snapshot\n' >"$snap" ;;
            pct) perl -pi -e 's/^((?:[^|]*\|){5})21\|/${1}999|/' "$snap" ;;
            pct-08) perl -pi -e 's/^((?:[^|]*\|){5})21\|/${1}08|/' "$snap" ;;
            pct-009) perl -pi -e 's/^((?:[^|]*\|){5})21\|/${1}009|/' "$snap" ;;
            bad-usage) perl -pi -e 's/\|1000\.0\.180000\|/|1000.0|/' "$snap" ;;
            bad-md5) perl -pi -e 's/\|[0-9a-f]{32}\|/|zzzz|/' "$snap" ;;
            old-version) perl -pi -e 's/^v3\|/v2|/' "$snap" ;;
            bad-epoch) perl -pi -e 's/\|none\|/|..|/' "$snap" ;;
        esac
        _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect "ctx-corrupt-$i" 0 0 absent
    done

    # 10. Claude renders never write a snapshot, never hold, and drop a GPT one
    #     (a /model switch away from GPT and back must not resurrect it).
    _ctx_case claude
    _ctx_pos $S claude-opus-4-8 $W pos21; _ctx_expect ctx-claude-no-write 21 0 absent
    _ctx_pos $S $M $W pos21
    _ctx_pos $S claude-opus-4-8 $W pos10; _ctx_expect ctx-claude-drops-gpt 10 0 absent
    _ctx_asst "$tr" $M pos10
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-claude-then-gpt-zero 0 0 absent

    # 11. A failed snapshot replacement (here the rename) must not leave the
    #     older value behind: a proven 10% whose write fails, then an all-zero
    #     frame, shows the native 0%, never a resurrected dim 21%.
    local failbin="$d/failbin"
    mkdir -p "$failbin"
    printf '#!/bin/sh\nexit 1\n' >"$failbin/mv"; chmod +x "$failbin/mv"
    _ctx_case write-fail
    _ctx_pos $S $M $W pos21; _ctx_expect ctx-write-fail-seed 21 0 present
    _ctx_pos $S $M $W pos10 PATH="$failbin:$PATH"; _ctx_expect ctx-write-fail-drops-old 10 0 absent
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)"; _ctx_expect ctx-write-fail-then-zero 0 0 absent

    # 12. Context export marks a held value as held/stale and never pairs it
    #     with the transient zero counters; the next native frame is fresh.
    local xd="$d/export" xf="$d/export/$S.json"
    _ctx_case export-held
    _ctx_pos $S $M $W pos21 STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$xd"
    _ctx_run "$(_ctx_json $S $M "$tr" $W zero)" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$xd"
    _ctx_expect ctx-export-held-render 21 1 present
    if jq -e '.used_pct == 21 and .source == "held" and .stale == true and .used_tokens == null and .context_window_size == 872000 and .effective_model_id == "gpt-6.1-sol"' "$xf" >/dev/null 2>&1; then
        _rl_pass ctx-export-held
    else _rl_fail ctx-export-held "record: $(cat "$xf" 2>/dev/null)"; fi
    _ctx_run "$(_ctx_json $S $M "$tr" $W pos21)" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$xd"
    if jq -e '.used_pct == 21 and .source == "native" and .stale == false and .used_tokens == 181000' "$xf" >/dev/null 2>&1; then
        _rl_pass ctx-export-held-recovered
    else _rl_fail ctx-export-held-recovered "record: $(cat "$xf" 2>/dev/null)"; fi
}

# ── Context export tests ───────────────────────────────────────────────────
# STATUSLINE_CTX_EXPORT=1 writes one private JSON record per session (README
# "Context export"). Off by default; the render contract (2 lines, exit 0,
# empty stderr) holds on every failure path, and a failed publication never
# replaces or corrupts the previous record.
ctx_export_tests() {
    printf '\n'
    printf 'Context export tests\n'
    printf '%s\n' "------------------------------------------------------------"

    local d="$SCRATCH/ctxexport" out err rc reason f json mode i
    mkdir -p "$d"
    out="$d/out"; err="$d/err"
    _cx_json() {  # sid context_window-json-or-empty [model id] [version]
        printf '{"version":"%s","model":{"display_name":"Opus","id":"%s"},"cwd":"/home/test/cx","session_id":"%s"%s}' \
            "${4:-2.1.296}" "${3:-claude-opus-5-5}" "$1" "${2:+,\"context_window\":$2}"
    }
    local NATIVE='{"remaining_percentage":58.4,"used_percentage":41.6,"context_window_size":1000000,"current_usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":20,"cache_read_input_tokens":415000}}'
    local TOKENS='{"context_window_size":200000,"current_usage":{"input_tokens":1000,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":49000}}'
    _cx_run() {  # <json> [env...]
        local json="$1"; shift
        ( cd "$SCRATCH" && printf '%s' "$json" | env "$@" bash "$STATUSLINE" ) >"$out" 2>"$err"
        rc=$?
    }
    _cx_contract() {  # name: render contract after _cx_run
        local lines
        lines=$(wc -l <"$out" | tr -d ' ')
        reason=""
        if [ "$rc" -ne 0 ]; then reason="exit $rc"
        elif [ -s "$err" ]; then reason="non-empty stderr: $(head -1 "$err")"
        elif [ "$lines" -ne 2 ]; then reason="expected 2 lines, got $lines"; fi
        if [ -z "$reason" ]; then _rl_pass "$1"; else _rl_fail "$1" "$reason"; fi
    }
    _cx_check() {  # name file jq-filter: the record parses and the filter holds
        if [ -f "$2" ] && jq -e "$3" "$2" >/dev/null 2>&1; then _rl_pass "$1"
        else _rl_fail "$1" "record: $(head -c 300 "$2" 2>/dev/null || echo missing)"; fi
    }

    # 1. Off by default (and for any value but 1): nothing is created.
    _cx_run "$(_cx_json cx-off "$NATIVE")" XDG_STATE_HOME="$d/off" CC_STATUSLINE_CTX_EXPORT_DIR=
    _cx_contract ctx-export-off-render
    _cx_run "$(_cx_json cx-off "$NATIVE")" STATUSLINE_CTX_EXPORT=true XDG_STATE_HOME="$d/off" CC_STATUSLINE_CTX_EXPORT_DIR=
    if [ ! -e "$d/off" ]; then _rl_pass ctx-export-off-default
    else _rl_fail ctx-export-off-default "created $(find "$d/off" | head -3)"; fi

    # 2. Native reading at the default XDG path: full schema, private modes.
    _cx_run "$(_cx_json cx-native "$NATIVE")" STATUSLINE_CTX_EXPORT=1 XDG_STATE_HOME="$d/state" \
        CC_STATUSLINE_CTX_EXPORT_DIR= CC_STATUSLINE_NOW=1700000123
    _cx_contract ctx-export-native-render
    f="$d/state/cc-statusline/ctx/cx-native.json"
    _cx_check ctx-export-native-record "$f" '. == {"v":1,"session_id":"cx-native","used_pct":42,"used_tokens":415030,"context_window_size":1000000,"source":"native","stale":false,"ts":1700000123,"model_id":"claude-opus-5-5","effective_model_id":"claude-opus-5-5","cc_version":"2.1.296"}'
    if [ "$(wc -l <"$f" | tr -d ' ')" = "1" ]; then _rl_pass ctx-export-one-line
    else _rl_fail ctx-export-one-line "not one line"; fi
    mode="$(ls -l "$f" | cut -c1-10) $(ls -ld "$d/state/cc-statusline/ctx" | cut -c1-10) $(ls -ld "$d/state/cc-statusline" | cut -c1-10)"
    if [ "$mode" = "-rw------- drwx------ drwx------" ]; then _rl_pass ctx-export-modes
    else _rl_fail ctx-export-modes "modes: $mode"; fi
    if [ -z "$(find "$d/state" -name '*.tmp.*')" ]; then _rl_pass ctx-export-no-tmp
    else _rl_fail ctx-export-no-tmp "leftover tmp"; fi

    # 3. ts is publication time: an unchanged reading still advances it.
    _cx_run "$(_cx_json cx-native "$NATIVE")" STATUSLINE_CTX_EXPORT=1 XDG_STATE_HOME="$d/state" \
        CC_STATUSLINE_CTX_EXPORT_DIR= CC_STATUSLINE_NOW=1700000200
    _cx_check ctx-export-ts-advances "$f" '.ts == 1700000200 and .used_pct == 42'

    # 4. A relative XDG_STATE_HOME is invalid per the spec: HOME/.local/state.
    _cx_run "$(_cx_json cx-rel "$NATIVE")" STATUSLINE_CTX_EXPORT=1 XDG_STATE_HOME=relative/state \
        CC_STATUSLINE_CTX_EXPORT_DIR=
    _cx_check ctx-export-relative-xdg "$HOME/.local/state/cc-statusline/ctx/cx-rel.json" '.source == "native"'
    rm -rf "$SCRATCH/relative"

    # 5. Token fallback (no remaining_percentage) is a measurement too.
    _cx_run "$(_cx_json cx-tok "$TOKENS")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/seam"
    _cx_contract ctx-export-tokens-render
    _cx_check ctx-export-tokens "$d/seam/cx-tok.json" '.source == "tokens" and .used_pct == 25 and .used_tokens == 50000 and .context_window_size == 200000'

    # 6. Display defaults are not readings: missing, null and malformed
    #    context all render 0% / 200k but export source "unknown".
    for i in absent:'' \
             null:'{"remaining_percentage":null,"context_window_size":200000,"current_usage":null}' \
             string:'{"remaining_percentage":"58","context_window_size":200000}' \
             range:'{"remaining_percentage":150,"context_window_size":200000}' \
             badsize:'{"context_window_size":"big","current_usage":{"input_tokens":5}}' \
             badusage:'{"context_window_size":200000,"current_usage":{"input_tokens":"5"}}' \
             emptyusage:'{"context_window_size":200000,"current_usage":{}}' \
             nullusage:'{"context_window_size":200000,"current_usage":{"input_tokens":null,"cache_creation_input_tokens":null,"cache_read_input_tokens":null}}' \
             partial:'{"context_window_size":200000,"current_usage":{"input_tokens":5,"cache_read_input_tokens":5}}' \
             negative:'{"context_window_size":200000,"current_usage":{"input_tokens":-5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}' \
             fraction:'{"context_window_size":200000,"current_usage":{"input_tokens":1.5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}' \
             huge:'{"context_window_size":200000,"current_usage":{"input_tokens":1e16,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}' \
             fracsize:'{"context_window_size":200000.5,"current_usage":{"input_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}' \
             hugesize:'{"context_window_size":1e9,"current_usage":{"input_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}'; do
        _cx_run "$(_cx_json "cx-${i%%:*}" "${i#*:}")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/seam"
        _cx_contract "ctx-export-unknown-${i%%:*}-render"
        _cx_check "ctx-export-unknown-${i%%:*}" "$d/seam/cx-${i%%:*}.json" '.source == "unknown" and .used_tokens == null and .stale == false'
    done
    _cx_check ctx-export-size-null "$d/seam/cx-absent.json" '.context_window_size == null and .used_pct == 0'

    # 7. Strings that would need JSON escaping fail their gate and become "".
    _cx_run "$(_cx_json cx-esc "$NATIVE" 'opus\"x' '2.1 \"x')" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/seam"
    _cx_check ctx-export-gated-strings "$d/seam/cx-esc.json" '.model_id == "" and .effective_model_id == "" and .cc_version == ""'

    # 8. A session id unsafe as a file name writes nothing.
    rm -rf "$d/badsid"
    for i in '../x' 'a/b' '' 'a b'; do
        _cx_run "$(_cx_json "$i" "$NATIVE")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/badsid"
        _cx_contract "ctx-export-badsid-render-[$i]"
    done
    if [ ! -e "$d/badsid" ] && [ ! -e "$d/x.json" ]; then _rl_pass ctx-export-badsid-nothing
    else _rl_fail ctx-export-badsid-nothing "wrote something"; fi

    # 9. The directory path is a regular file: render intact, nothing written.
    : >"$d/notadir"
    _cx_run "$(_cx_json cx-nd "$NATIVE")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/notadir"
    _cx_contract ctx-export-notadir-render
    if [ ! -s "$d/notadir" ]; then _rl_pass ctx-export-notadir-untouched
    else _rl_fail ctx-export-notadir-untouched "file changed"; fi

    # 10. A failed publication keeps the previous valid record and its tmp is
    #     cleaned up.
    local failbin="$d/failbin"
    mkdir -p "$failbin"
    printf '#!/bin/sh\nexit 1\n' >"$failbin/mv"; chmod +x "$failbin/mv"
    _cx_run "$(_cx_json cx-keep "$NATIVE")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/keep" CC_STATUSLINE_NOW=1700000001
    _cx_run "$(_cx_json cx-keep "$TOKENS")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/keep" CC_STATUSLINE_NOW=1700000002 \
        PATH="$failbin:$PATH"
    _cx_contract ctx-export-fail-render
    _cx_check ctx-export-fail-keeps-old "$d/keep/cx-keep.json" '.ts == 1700000001 and .source == "native"'
    if [ "$(find "$d/keep" -type f -name "*.json*" | wc -l | tr -d " ")" = "1" ]; then _rl_pass ctx-export-fail-no-tmp
    else _rl_fail ctx-export-fail-no-tmp "leftover: $(ls "$d/keep")"; fi

    # 11. Atomic replace: a reader racing parallel writers always parses a
    #     complete record.
    _cx_run "$(_cx_json cx-race "$NATIVE")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/race"
    json=$(_cx_json cx-race "$NATIVE")
    for i in 1 2 3 4 5 6 7 8; do
        ( cd "$SCRATCH" && printf '%s' "$json" | STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$d/race" \
            CC_STATUSLINE_NOW=$((1700000000 + i)) bash "$STATUSLINE" >/dev/null 2>&1 ) &
    done
    reason=""
    for i in $(seq 1 60); do
        jq -e '.session_id == "cx-race"' "$d/race/cx-race.json" >/dev/null 2>&1 || { reason="torn read on pass $i"; break; }
    done
    wait
    if [ -z "$reason" ]; then _rl_pass ctx-export-atomic-race; else _rl_fail ctx-export-atomic-race "$reason"; fi

    # 12. Daily GC: a missing stamp sweeps records far past seven days and old
    #     temporaries, keeping fresh records, foreign names and this session.
    local g="$d/gc" old=202001010000
    _cx_gc_seed() {  # fresh set of files around the sweep
        rm -rf "$g"; mkdir -p "$g"
        printf '{}\n' >"$g/old-a.json"; printf '{}\n' >"$g/fresh-b.json"
        printf 'x\n' >"$g/notes.txt"; printf 'x\n' >"$g/old-c.json.tmp.123"; printf 'x\n' >"$g/.gc.tmp.9"
        printf '{}\n' >"$g/cx-gc.json"
        touch -t $old "$g/old-a.json" "$g/notes.txt" "$g/old-c.json.tmp.123" "$g/.gc.tmp.9" "$g/cx-gc.json"
    }
    _cx_gc_run() {  # now [extra env]
        local now="$1"; shift
        _cx_run "$(_cx_json cx-gc "$NATIVE")" STATUSLINE_CTX_EXPORT=1 CC_STATUSLINE_CTX_EXPORT_DIR="$g" \
            CC_STATUSLINE_NOW="$now" "$@"
    }
    _cx_gc_seed
    _cx_gc_run 1700000000; _cx_contract ctx-export-gc-render
    if [ ! -e "$g/old-a.json" ] && [ ! -e "$g/old-c.json.tmp.123" ] && [ ! -e "$g/.gc.tmp.9" ] \
        && [ -f "$g/fresh-b.json" ] && [ -f "$g/notes.txt" ]; then _rl_pass ctx-export-gc-sweep
    else _rl_fail ctx-export-gc-sweep "left: $(ls -A "$g" | tr '\n' ' ')"; fi
    _cx_check ctx-export-gc-own-record "$g/cx-gc.json" '.ts == 1700000000'
    if [ "$(cat "$g/.gc")" = "1700000000" ]; then _rl_pass ctx-export-gc-stamp
    else _rl_fail ctx-export-gc-stamp "stamp: $(cat "$g/.gc" 2>/dev/null)"; fi
    # Within a day the stamp throttles; a day later it sweeps again.
    printf '{}\n' >"$g/old-d.json"; touch -t $old "$g/old-d.json"
    _cx_gc_run 1700086399
    if [ -f "$g/old-d.json" ]; then _rl_pass ctx-export-gc-throttled
    else _rl_fail ctx-export-gc-throttled "swept within a day"; fi
    _cx_gc_run 1700086400
    if [ ! -e "$g/old-d.json" ] && [ "$(cat "$g/.gc")" = "1700086400" ]; then _rl_pass ctx-export-gc-next-day
    else _rl_fail ctx-export-gc-next-day "not swept after a day"; fi
    # A future or malformed stamp is expired.
    for i in future:1800000000 junk:abc; do
        printf '{}\n' >"$g/old-e.json"; touch -t $old "$g/old-e.json"
        printf '%s\n' "${i#*:}" >"$g/.gc"
        _cx_gc_run 1700100000
        if [ ! -e "$g/old-e.json" ]; then _rl_pass "ctx-export-gc-stamp-${i%%:*}"
        else _rl_fail "ctx-export-gc-stamp-${i%%:*}" "not swept"; fi
    done
    # A symlink is never followed or removed.
    : >"$d/gc-target"; ln -sf "$d/gc-target" "$g/link.json"; rm -f "$g/.gc"
    _cx_gc_run 1700200000
    if [ -L "$g/link.json" ] && [ -e "$d/gc-target" ]; then _rl_pass ctx-export-gc-symlink
    else _rl_fail ctx-export-gc-symlink "symlink or target removed"; fi
}

synthwave_cell_tests() {
    local d="$SCRATCH/synthwave-cells" layout status glyph rgb out err cell rc
    mkdir -p "$d"
    out="$d/out"; err="$d/err"
    for layout in wide phone; do
        local -a viewport=()
        [ "$layout" != phone ] || viewport=(COLUMNS=40)
        for status in operational incident:test degraded_performance:test major_outage:test; do
            case "$status" in
                operational) glyph="✓"; rgb='5;217;232' ;;
                incident:*) glyph="⚠"; rgb='249;200;14' ;;
                degraded*) glyph="~"; rgb='249;200;14' ;;
                *) glyph="✗"; rgb='255;42;109' ;;
            esac
            printf '%s\n' "$status" >"$d/gh"
            (cd "$d" && env ${viewport[@]+"${viewport[@]}"} STATUSLINE_THEME=synthwave STATUSLINE_LAYOUT="$layout" STATUSLINE_WIDTH=130 \
                STATUSLINE_PEERS=0 STATUSLINE_UPDATE_CHECK=0 CC_STATUSLINE_GH_CACHE="$d/gh" \
                CC_STATUSLINE_GH_FETCH=/nonexistent CC_STATUSLINE_SVC_CACHE="$d/no-svc" \
                bash "$STATUSLINE" <"$FIXTURES/08-long-dir.json" >"$out" 2>"$err")
            rc=$?
            cell=$(head -1 "$out" | perl -CSDA -e '
                my $want = shift @ARGV; my $line = <STDIN> // "";
                my ($fg, $bg) = ("", "");
                while ($line =~ /(\e\]8;;.*?(?:\a|\e\\)|\e\[[0-9;]*m|.)/sg) {
                    my $t = $1;
                    ($fg, $bg) = ("", "") if $t eq "\e[0m";
                    $fg = $1 if $t =~ /\e\[38;2;([0-9]+;[0-9]+;[0-9]+)/;
                    $bg = $1 if $t =~ /\e\[48;2;([0-9]+;[0-9]+;[0-9]+)m/;
                    if ($t eq $want) { print "$fg|$bg"; last; }
                }
            ' "$glyph")
            if [ "$rc" = 0 ] && [ ! -s "$err" ] && [ "$cell" = "$rgb|26;16;51" ]; then _rl_pass "synthwave-cell-$layout-$glyph"
            else _rl_fail "synthwave-cell-$layout-$glyph" "wrong glyph color/surface: $cell"; fi
        done
    done
    if _has "$(cat "$out")" $'\e[48;2;255;42;109m' && _has "$(cat "$out")" $'\e[48;2;5;217;232m'; then
        _rl_pass synthwave-bright-endpoints
    else _rl_fail synthwave-bright-endpoints "bright gradient endpoint absent"; fi
}

# Context token pair: the native percentage is compaction progress (CC >=
# v2.1.336), paired with measured tokens over the model's full window.
ctx_pair_tests() {
    local d="$SCRATCH/ctx-pair" out err l2 name
    mkdir -p "$d"; out="$d/out"; err="$d/err"
    _pair_json() {  # <pct> <window-json> <current_usage-json>
        printf '{"model":{"display_name":"Claude Opus 5.5","id":"claude-opus-5-5"},"cwd":"/home/test/pair",'
        printf '"context_window":{"used_percentage":%s,"remaining_percentage":%s,' "$1" "$((100 - $1))"
        printf '"context_window_size":%s,"current_usage":%s},' "$2" "$3"
        printf '"cost":{"total_duration_ms":300000},"session_id":"ctx-pair"}'
    }
    _pair_use() { printf '{"input_tokens":%s,"output_tokens":7,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s}' "$1" "$2" "$3"; }
    _pair_run() {  # <json> [env...]
        local json="$1"; shift
        ( cd "$SCRATCH" && printf '%s' "$json" | env CC_STATUSLINE_RL_CACHE="$d/rl" \
            CC_STATUSLINE_CTX_CACHE="$d/ctx" STATUSLINE_WIDTH=130 COLUMNS=200 "$@" bash "$STATUSLINE" ) >"$out" 2>"$err"
        l2=$(_rl_l2 "$out")
    }
    _pair_case() {  # <name> <want-substring> <reject-substring> <json> [env...]
        local nm="$1" want="$2" reject="$3" json="$4"; shift 4
        _pair_run "$json" "$@"
        if [ -s "$err" ]; then _rl_fail "$nm" "non-empty stderr: $(head -1 "$err")"
        elif [ "$(wc -l <"$out" | tr -d ' ')" -ne 2 ]; then _rl_fail "$nm" "expected 2 lines"
        elif [ -n "$want" ] && ! _has "$l2" "$want"; then _rl_fail "$nm" "missing '$want': $l2"
        elif [ -n "$reject" ] && _has "$l2" "$reject"; then _rl_fail "$nm" "unexpected '$reject': $l2"
        else _rl_pass "$nm"; fi
    }
    # Compaction-relative percentage (75513 of ~400k) beside full-window tokens.
    _pair_case ctx-pair-compact-window "19% · 76k/1M" "of 1000k" \
        "$(_pair_json 19 1000000 "$(_pair_use 13 500 75000)")"
    _pair_case ctx-pair-200k "60% · 120k/200k" "" "$(_pair_json 60 200000 "$(_pair_use 120000 0 0)")"
    _pair_case ctx-pair-round-to-m "99% · 1M/1M" "1000k" "$(_pair_json 99 1000000 "$(_pair_use 999700 0 0)")"
    _pair_case ctx-pair-decimal-m "62% · 1.2M/2M" "" "$(_pair_json 62 2000000 "$(_pair_use 1240000 0 0)")"
    _pair_case ctx-pair-small "0% · 512/1M" "" "$(_pair_json 0 1000000 "$(_pair_use 512 0 0)")"
    _pair_case ctx-pair-odd-window "5% · 6k/128k" "" "$(_pair_json 5 128000 "$(_pair_use 6400 0 0)")"
    # Hidden: no response yet / after /compact, and any unvalidated input.
    _pair_case ctx-pair-null-usage "0%" "/1M" "$(_pair_json 0 1000000 null)"
    _pair_case ctx-pair-zero-usage "0%" "/1M" "$(_pair_json 0 1000000 "$(_pair_use 0 0 0)")"
    _pair_case ctx-pair-bad-window "19%" "76k/" "$(_pair_json 19 '"1000000"' "$(_pair_use 75513 0 0)")"
    _pair_case ctx-pair-zero-window "19%" "76k/" "$(_pair_json 19 0 "$(_pair_use 75513 0 0)")"
    _pair_case ctx-pair-float-window "19%" "76k/" "$(_pair_json 19 1000000.5 "$(_pair_use 75513 0 0)")"
    _pair_case ctx-pair-neg-counter "19%" "/1M" "$(_pair_json 19 1000000 "$(_pair_use -5 0 75513)")"
    _pair_case ctx-pair-float-counter "19%" "/1M" "$(_pair_json 19 1000000 "$(_pair_use 1.5 0 75513)")"
    # Phone keeps the bare percentage.
    _pair_case ctx-pair-phone "ctx 19%" "76k" \
        "$(_pair_json 19 1000000 "$(_pair_use 13 500 75000)")" STATUSLINE_LAYOUT=phone
}

# Classic's literal bytes come from main 108227a, with deterministic inputs.
# The golden files predate the pace marker and growing bars, so this also proves
# STATUSLINE_PACE=arrow STATUSLINE_BAR_WIDTH=5 restores the old bytes exactly.
classic_golden_tests() {
    local d="$SCRATCH/classic-golden" layout out err rc
    mkdir -p "$d/home/.claude"
    printf 'operational\n' >"$d/svc"; printf 'incident:golden\n' >"$d/gh"; printf 'v99.0.0\n' >"$d/upd"
    out="$d/out"; err="$d/err"
    for layout in wide phone; do
        local -a viewport=()
        [ "$layout" != phone ] || viewport=(COLUMNS=40)
        (cd "$d" && env ${viewport[@]+"${viewport[@]}"} HOME="$d/home" XDG_CONFIG_HOME="$d/xdg" \
            CLAUDE_EFFORT=medium STATUSLINE_THEME=classic STATUSLINE_LAYOUT="$layout" STATUSLINE_WIDTH=130 \
            STATUSLINE_PACE=arrow STATUSLINE_BAR_WIDTH=5 \
            STATUSLINE_PROFILE=0 STATUSLINE_TAB_TITLE=0 CC_STATUSLINE_NOW=1700000000 CC_STATUSLINE_RL_KEY="" \
            CC_STATUSLINE_SESSIONS_DIR="$d/none" CC_STATUSLINE_CTX_CACHE="$d/ctx" CC_STATUSLINE_RL_CACHE="$d/rl" \
            CC_STATUSLINE_SVC_CACHE="$d/svc" CC_STATUSLINE_GH_CACHE="$d/gh" CC_STATUSLINE_UPDATE_CACHE="$d/upd" \
            bash "$STATUSLINE" <"$FIXTURES/01-happy-path.json" >"$out" 2>"$err")
        rc=$?
        if [ "$rc" = 0 ] && [ ! -s "$err" ] && cmp -s "$out" "$SCRIPT_DIR/golden/classic-$layout.ansi"; then
            _rl_pass "classic-golden-$layout"
        else _rl_fail "classic-golden-$layout" "original main bytes changed: $(head -1 "$err")"; fi
    done
}

# No OS setting is read: local command shims drive every probe and cache case.
appearance_tests() {
    local d="$SCRATCH/appearance-tests" bin cache log out err rc want name record
    bin="$d/bin"; cache="$d/cache"; log="$d/probes"; out="$d/out"; err="$d/err"
    mkdir -p "$bin" "$d/minbin"
    cat >"$bin/uname" <<'OS'
#!/bin/sh
printf 'uname\n' >>"$AP_TEST_LOG"
printf '%s\n' "${AP_TEST_OS:-Darwin}"
OS
    cat >"$bin/defaults" <<'PROBE'
#!/bin/sh
printf 'probe\n' >>"$AP_TEST_LOG"
printf '%s\n' "${AP_TEST_ANSWER:-Dark}"
exit "${AP_TEST_RC:-0}"
PROBE
    cp "$bin/defaults" "$bin/gsettings"
    chmod +x "$bin/uname" "$bin/defaults" "$bin/gsettings"
    local cmd real
    for cmd in bash date mkdir chmod mktemp mv rm timeout; do
        real=$(command -v "$cmd") || continue
        ln -s "$real" "$d/minbin/$cmd"
    done
    ln -s "$bin/uname" "$d/minbin/uname"
    _ap_run() {
        want="$1"; name="$2"; shift 2
        env -u CC_STATUSLINE_APPEARANCE PATH="$bin:$PATH" CC_STATUSLINE_APPEARANCE_CACHE="$cache" \
            CC_STATUSLINE_NOW=1700000000 AP_TEST_LOG="$log" AP_TEST_OS=Darwin AP_TEST_ANSWER=Dark AP_TEST_RC=0 \
            "$@" /bin/bash "$STATUSLINE" --resolve-theme tokyo-auto >"$out" 2>"$err"
        rc=$?
        if [ "$rc" = 0 ] && [ ! -s "$err" ] && [ "$(cat "$out")" = "$want" ]; then _rl_pass "$name"
        else _rl_fail "$name" "wanted $want, got $(cat "$out"), stderr: $(head -1 "$err")"; fi
    }
    _ap_cold() { rm -f "$cache"; : >"$log"; _ap_run "$@"; }
    _ap_cold tokyo-night appearance-force-dark CC_STATUSLINE_APPEARANCE=dark
    _ap_cold tokyo-day appearance-force-light CC_STATUSLINE_APPEARANCE=light
    if [ ! -s "$log" ] && [ ! -e "$cache" ]; then _rl_pass appearance-force-no-probe
    else _rl_fail appearance-force-no-probe "forced appearance probed/wrote a cache"; fi
    _ap_cold tokyo-night appearance-mac-dark
    _ap_cold tokyo-day appearance-mac-light AP_TEST_ANSWER=Light
    _ap_cold tokyo-day appearance-mac-missing-key AP_TEST_RC=1 AP_TEST_ANSWER=''
    for rc in 5 124 137; do _ap_cold tokyo-night "appearance-mac-failure-$rc" AP_TEST_RC="$rc"; done
    _ap_cold tokyo-night appearance-linux-dark AP_TEST_OS=Linux AP_TEST_ANSWER="'prefer-dark'"
    _ap_cold tokyo-day appearance-linux-light AP_TEST_OS=Linux AP_TEST_ANSWER="'prefer-light'"
    _ap_cold tokyo-day appearance-linux-default AP_TEST_OS=Linux AP_TEST_ANSWER="'default'"
    _ap_cold tokyo-night appearance-linux-unknown AP_TEST_OS=Linux AP_TEST_ANSWER="'unknown'"
    _ap_cold tokyo-night appearance-linux-failure AP_TEST_OS=Linux AP_TEST_RC=1
    _ap_cold tokyo-night appearance-mac-no-tool PATH="$d/minbin"
    _ap_cold tokyo-night appearance-linux-no-tool PATH="$d/minbin" AP_TEST_OS=Linux
    printf '1700000000|light\n' >"$cache"; : >"$log"
    _ap_run tokyo-day appearance-cache-hot
    if [ ! -s "$log" ]; then _rl_pass appearance-cache-no-probe; else _rl_fail appearance-cache-no-probe "hot cache probed"; fi
    printf '1699999941|light\n' >"$cache"; : >"$log"
    _ap_run tokyo-day appearance-cache-59s
    printf '1699999940|light\n' >"$cache"; : >"$log"
    _ap_run tokyo-night appearance-cache-60s
    printf '1700000001|light\n' >"$cache"; : >"$log"
    _ap_run tokyo-night appearance-cache-future
    for record in 'garbage' 'x|light' '1700000000|bad' '999999999999999|light' '1700000000|light|extra' $'1700000000|light\nextra' 'a[$(touch '"$d/NEVER_RUN_APPEARANCE"')]|dark'; do
        printf '%s\n' "$record" >"$cache"; : >"$log"
        _ap_run tokyo-night appearance-cache-malformed
        [ -s "$log" ] || _rl_fail appearance-cache-malformed-probe "bad record did not refresh"
    done
    if [ ! -e "$d/NEVER_RUN_APPEARANCE" ]; then _rl_pass appearance-cache-no-eval; else _rl_fail appearance-cache-no-eval "cache arithmetic executed data"; fi
    _ap_cold tokyo-night appearance-failure-cached AP_TEST_RC=124
    : >"$log"
    _ap_run tokyo-night appearance-failure-not-reprobed AP_TEST_ANSWER=Light
    if [ ! -s "$log" ] && [ "$(cat "$cache")" = '1700000000|dark' ]; then _rl_pass appearance-fallback-record
    else _rl_fail appearance-fallback-record "failure fallback not cached"; fi
    local mode
    mode=$(perl -e 'printf "%o", (stat($ARGV[0]))[2] & 0777' "$cache")
    if [ "$mode" = 600 ]; then _rl_pass appearance-cache-private; else _rl_fail appearance-cache-private "mode $mode"; fi
}

# Left peer counts and the right update notice use independent backgrounds.
theme_right_contrast_tests() {
    local d="$SCRATCH/theme-right" repo reg fixture out err theme bg peer_bg idle upd
    repo="$d/repo"; reg="$d/sessions"; fixture="$d/input.json"
    out="$d/out"; err="$d/err"
    mkdir -p "$repo" "$reg"
    git -C "$repo" init -q -b main 2>/dev/null
    jq --arg cwd "$repo" '.cwd=$cwd | .session_id="theme-self"' "$FIXTURES/01-happy-path.json" >"$fixture"
    jq -n --arg cwd "$repo" --argjson pid "$$" \
        '{cwd:$cwd,pid:$pid,sessionId:"theme-self",status:"busy",name:"self"}' >"$reg/self.json"
    jq -n --arg cwd "$repo" --argjson pid "$$" \
        '{cwd:$cwd,pid:$pid,sessionId:"theme-idle",status:"idle",name:"idle"}' >"$reg/idle.json"
    printf 'v99.0.0\n' >"$d/update"
    for theme in tokyo-night tokyo-day tokyo-auto gruvbox dracula catppuccin lumen-dark lumen-light halo-dark halo-light; do
        (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=200 STATUSLINE_HYPERLINKS=0 \
            CC_STATUSLINE_SESSIONS_DIR="$reg" CC_STATUSLINE_PROJECTS_DIR="$d/no-projects" \
            CC_STATUSLINE_UPDATE_CACHE="$d/update" bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
        case "$theme" in
            tokyo-night|tokyo-auto) bg="41;46;66"; peer_bg="41;46;66" ;;
            tokyo-day) bg="208;213;227"; peer_bg="$bg" ;;
            gruvbox) bg="214;93;14"; peer_bg="80;73;69" ;;
            dracula) bg="68;71;90"; peer_bg="68;71;90" ;;
            catppuccin) bg="249;226;175"; peer_bg="49;50;68" ;;
            lumen-dark) bg="34;38;46"; peer_bg="27;30;37" ;;
            lumen-light) bg="220;220;226"; peer_bg="228;228;233" ;;
            halo-dark) bg="143;196;255"; peer_bg="36;40;56" ;;
            halo-light) bg="58;102;204"; peer_bg="230;231;238" ;;
        esac
        idle=$(head -1 "$out" | perl -CS -ne 'print $1 if /\e\[38;2;([0-9;]+)m\x{25cb}1/')
        upd=$(head -1 "$out" | perl -CS -ne 'print $1 if /\e\[38;2;([0-9;]+)m(?:\e\[1m)?\x{21e1}/')
        if [ -s "$err" ]; then _rl_fail "theme-$theme-right-contrast" "non-empty stderr"
        elif [ -z "$idle" ] || [ "$idle" = "$peer_bg" ]; then _rl_fail "theme-$theme-right-contrast" "idle peer foreground missing or equals background"
        elif [ -z "$upd" ] || [ "$upd" = "$bg" ]; then _rl_fail "theme-$theme-right-contrast" "update foreground missing or equals background"
        else _rl_pass "theme-$theme-right-contrast"; fi
    done
}

# Themes use the same render contract as every fixture, in both task locales.
theme_tests() {
    # Isolate the rendering suite from host account discovery and from the
    # many files produced by unrelated tests. Account discovery is tested above.
    local SCRATCH="$SCRATCH/themes"
    local CC_STATUSLINE_RL_KEY="" CC_STATUSLINE_RL_CACHE="$SCRATCH/parent.rl"
    export CC_STATUSLINE_RL_KEY CC_STATUSLINE_RL_CACHE
    mkdir -p "$SCRATCH"
    printf '\ntheme matrix and phone sweep\n'
    local themes="classic hue-dark nord phosphor synthwave tokyo-night tokyo-day tokyo-auto gruvbox dracula catppuccin lumen-dark lumen-light halo-dark halo-light mono-dark mono-light mono-auto default"
    local theme f w SAFE_WIDTH
    local worker_slots
    worker_slots=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || printf '1')
    [[ "$worker_slots" =~ ^[1-9][0-9]{0,2}$ ]] || worker_slots=1
    [ "$worker_slots" -le 8 ] || worker_slots=8
    local -a theme_fixtures=() theme_widths=(110 50) sweep_cols=()
    if [ "${STATUSLINE_TEST_THEMES_FULL:-0}" = 1 ]; then
        theme_fixtures=("$FIXTURES"/*.json)
        theme_widths=(130 110 80 50 30)
        for ((w=20; w<=60; w++)); do sweep_cols+=("$w"); done
    else
        theme_fixtures=("$FIXTURES/01-happy-path.json" "$FIXTURES/08-long-dir.json"
            "$FIXTURES/10-line2-overflow.json" "$FIXTURES/18-session-name.json"
            "$FIXTURES/13-pct-100.json" "$FIXTURES/15-malformed-or-extreme.json")
        # Dense boundary coverage plus a four-column sweep, in regular CI.
        sweep_cols=(20 24 28 29 30 32 36 39 40 44 48 49 50 52 56 59 60 61)
    fi
    # Real repository state exercises branch joins, a GitHub alert, and the
    # right-aligned update group. This runs last, after other scratch tests.
    git -C "$SCRATCH" init -q -b feature/theme-phone-branch 2>/dev/null
    git -C "$SCRATCH" remote add origin https://github.com/example/theme-tests
    printf 'operational\n' >"$CC_STATUSLINE_SVC_CACHE"
    printf 'incident:test\n' >"$SCRATCH/theme-gh"
    printf 'v99.0.0\n' >"$CC_STATUSLINE_UPDATE_CACHE"
    local CC_STATUSLINE_GH_CACHE="$SCRATCH/theme-gh"
    local CC_STATUSLINE_GH_FETCH="$SCRATCH/no-gh-fetcher"
    export CC_STATUSLINE_GH_CACHE CC_STATUSLINE_GH_FETCH
    local CC_STATUSLINE_SESSIONS_DIR="$SCRATCH/theme-sessions"
    export CC_STATUSLINE_SESSIONS_DIR
    mkdir -p "$CC_STATUSLINE_SESSIONS_DIR"
    _theme_matrix_one() {
        local theme="$1" f w SAFE_WIDTH
        # Each parallel worker owns its cwd, transcripts and rate-cache files.
        local SCRATCH="$SCRATCH/matrix-$theme"
        mkdir -p "$SCRATCH"
        git -C "$SCRATCH" init -q -b feature/theme-phone-branch 2>/dev/null
        git -C "$SCRATCH" remote add origin https://github.com/example/theme-tests
        pass=0; fail=0; errors=()
        for f in "${theme_fixtures[@]}"; do
            for w in "${theme_widths[@]}"; do
                SAFE_WIDTH=$w
                STATUSLINE_THEME="$theme" STATUSLINE_WIDTH="$w" THEME_MATRIX=1 \
                    TEST_CASE_LABEL="theme-$theme-$(basename "$f" .json)-$w" run_one "$f"
            done
            SAFE_WIDTH=39
            STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=130 COLUMNS=40 THEME_MATRIX=1 \
                TEST_CASE_LABEL="theme-$theme-$(basename "$f" .json)-phone" run_one "$f"
        done
        for w in "${sweep_cols[@]}"; do
            SAFE_WIDTH=$((w-1))
            STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=130 COLUMNS="$w" THEME_MATRIX=1 \
                TEST_CASE_LABEL="theme-$theme-phone-sweep-$w" run_one "$FIXTURES/08-long-dir.json"
        done
        printf '%s %s\n' "$pass" "$fail" >"$SCRATCH/counts"
    }
    local -a theme_pids=()
    local pid tpass tfail
    for theme in $themes; do
        _theme_matrix_one "$theme" >"$SCRATCH/matrix-$theme.log" 2>&1 &
        theme_pids+=("$!")
        if [ "${#theme_pids[@]}" -eq "$worker_slots" ]; then
            for pid in "${theme_pids[@]}"; do wait "$pid" || _rl_fail theme-worker "worker failed"; done
            theme_pids=()
        fi
    done
    if [ "${#theme_pids[@]}" -gt 0 ]; then
    for pid in "${theme_pids[@]}"; do wait "$pid" || _rl_fail theme-worker "worker failed"; done
    fi
    for theme in $themes; do
        cat "$SCRATCH/matrix-$theme.log"
        if read -r tpass tfail <"$SCRATCH/matrix-$theme/counts"; then
            pass=$((pass+tpass)); fail=$((fail+tfail))
        else _rl_fail "theme-$theme-worker" "no result count"; fi
    done

    # A roomy wide render proves segmented assembly preserves all content.
    local fixture="$SCRATCH/theme-content.json"
    jq '.session_name="Theme topic" | .agent.name="theme-agent" | .mode="plan"' \
        "$FIXTURES/18-session-name.json" >"$fixture"
    printf '{"sessionId":"test-session-name","name":"theme-handle"}\n' >"$CC_STATUSLINE_SESSIONS_DIR/handle.json"
    local out="$SCRATCH/theme-contract.out" err="$SCRATCH/theme-contract.err" rc
    local base="" actual name
    for theme in classic tokyo-night tokyo-day tokyo-auto gruvbox dracula catppuccin lumen-dark lumen-light halo-dark halo-light mono-dark mono-light mono-auto; do
        (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=600 STATUSLINE_LAYOUT=wide \
            bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
        rc=$?; name="theme-$theme-content"
        local fail_reasons=()
        _render_contract "$out" "$err" "$rc" 600
        # Remove only decoration, preserving all text, dirty markers and alerts.
        actual=$(head -1 "$out" | _strip_ansi | perl -CS -pe \
            's/[\x{e0b0}\x{e0b2}\x{e0b4}\x{e0b6}\x{e0b8}\x{e0ba}\x{e0c0}\x{2502}]//g; s/\s+/ /g; s/^ | $//g')
        if [ "$theme" = "classic" ]; then base="$actual"; fi
        if [ "${#fail_reasons[@]}" -gt 0 ]; then _rl_fail "$name" "${fail_reasons[*]}"
        elif [ "$actual" != "$base" ]; then _rl_fail "$name" "content differs: $actual vs $base"
        else _rl_pass "$name"; fi
    done

    # Byte identity includes GH/provider links and the right update segment,
    # not just visible text. Compare all fixtures at every requested width.
    _theme_identity_one() {
        local f="$1" key baseline out err w theme name viewport width companion
        key=$(basename "$f" .json)
        local SCRATCH="$SCRATCH/identity-$key"
        local CC_STATUSLINE_RL_CACHE="$SCRATCH/rl"
        export CC_STATUSLINE_RL_CACHE
        mkdir -p "$SCRATCH"
        git -C "$SCRATCH" init -q -b feature/theme-phone-branch 2>/dev/null
        baseline="$SCRATCH/base"; out="$SCRATCH/out"; err="$SCRATCH/err"
        # Create every output before rendering so git status is stable.
        for name in base out err rl counts; do : >"$SCRATCH/$name"; done
        companion="$FIXTURES/$key.transcript.jsonl"
        [ ! -f "$companion" ] || cp "$companion" "$SCRATCH/$key.transcript.jsonl"
        pass=0; fail=0; errors=()
        for w in 130 110 80 50 30 phone; do
            viewport=130; width="$w"
            [ "$w" = phone ] && { viewport=40; width=130; }
            (cd "$SCRATCH" && COLUMNS="$viewport" STATUSLINE_WIDTH="$width" \
                bash "$STATUSLINE" <"$f" >"$baseline" 2>"$err")
            for theme in default bogus; do
                (cd "$SCRATCH" && STATUSLINE_THEME="$theme" COLUMNS="$viewport" STATUSLINE_WIDTH="$width" \
                    bash "$STATUSLINE" <"$f" >"$out" 2>"$err")
                name="theme-identity-$theme-$key-$w"
                if cmp -s "$baseline" "$out"; then _rl_pass "$name"
                else _rl_fail "$name" "unset and $theme differ in raw bytes"; fi
            done
        done
        printf '%s %s\n' "$pass" "$fail" >"$SCRATCH/counts"
    }
    theme_pids=()
    local key
    for f in "$FIXTURES"/*.json; do
        key=$(basename "$f" .json)
        _theme_identity_one "$f" >"$SCRATCH/identity-$key.log" 2>&1 &
        theme_pids+=("$!")
        if [ "${#theme_pids[@]}" -eq "$worker_slots" ]; then
            for pid in "${theme_pids[@]}"; do wait "$pid" || _rl_fail identity-worker "worker failed"; done
            theme_pids=()
        fi
    done
    if [ "${#theme_pids[@]}" -gt 0 ]; then
    for pid in "${theme_pids[@]}"; do wait "$pid" || _rl_fail identity-worker "worker failed"; done
    fi
    for f in "$FIXTURES"/*.json; do
        key=$(basename "$f" .json)
        cat "$SCRATCH/identity-$key.log"
        if read -r tpass tfail <"$SCRATCH/identity-$key/counts"; then
            pass=$((pass+tpass)); fail=$((fail+tfail))
        else _rl_fail "identity-$key-worker" "no result count"; fi
    done

    # Compare Synthwave to its own pre-gradient builder, including OSC 8 bytes.
    # Only the post-pass condition changes in this disposable script copy.
    local grad="$SCRATCH/gradient" plain="$SCRATCH/gradient/plain" locale
    mkdir -p "$grad"
    perl -pe 's/if \[ "\$THEME" = "synthwave" \]; then/if false; then/' "$STATUSLINE" >"$grad/statusline.sh"
    cp "$REPO_DIR/VERSION" "$grad/VERSION"
    jq '.cwd="/home/test/日本語目录"' "$fixture" >"$grad/input"
    for locale in normal C; do
        (cd "$SCRATCH" && GIT_DIR="$grad/no-git" STATUSLINE_THEME=synthwave STATUSLINE_WIDTH=130 \
            STATUSLINE_HYPERLINKS=1 STATUSLINE_UPDATE_CHECK=0 STATUSLINE_PEERS=0 \
            bash "$grad/statusline.sh" <"$grad/input" >"$plain" 2>"$err")
        if [ "$locale" = C ]; then
            (cd "$SCRATCH" && LC_ALL=C GIT_DIR="$grad/no-git" STATUSLINE_THEME=synthwave STATUSLINE_WIDTH=130 \
                STATUSLINE_HYPERLINKS=1 STATUSLINE_UPDATE_CHECK=0 STATUSLINE_PEERS=0 \
                bash "$STATUSLINE" <"$grad/input" >"$out" 2>"$err")
        else
            (cd "$SCRATCH" && GIT_DIR="$grad/no-git" STATUSLINE_THEME=synthwave STATUSLINE_WIDTH=130 \
                STATUSLINE_HYPERLINKS=1 STATUSLINE_UPDATE_CHECK=0 STATUSLINE_PEERS=0 \
                bash "$STATUSLINE" <"$grad/input" >"$out" 2>"$err")
        fi
        rc=$?; name="theme-synthwave-gradient-text-$locale"
        local fail_reasons=()
        _render_contract "$out" "$err" "$rc" 130
        base=$(head -1 "$plain" | _strip_ansi); actual=$(head -1 "$out" | _strip_ansi)
        if [ "${#fail_reasons[@]}" -gt 0 ]; then _rl_fail "$name" "${fail_reasons[*]}"
        elif [ "$base" = "$actual" ] && _has "$actual" '日本語目录'; then _rl_pass "$name"
        else _rl_fail "$name" "gradient changed non-ASCII visible text"; fi
        base=$(head -1 "$plain" | perl -ne 'print "$&\n" while /\e\]8;;.*?(?:\a|\e\\)/g')
        actual=$(head -1 "$out" | perl -ne 'print "$&\n" while /\e\]8;;.*?(?:\a|\e\\)/g')
        if [ -n "$base" ] && [ "$base" = "$actual" ]; then _rl_pass "theme-synthwave-gradient-links-$locale"
        else _rl_fail "theme-synthwave-gradient-links-$locale" "gradient changed OSC 8 wrappers"; fi
    done

    # Each theme retains the glyph meanings and distinct alert foregrounds.
    local status glyph good caution bad rgb
    for theme in $themes; do
        good=""; caution=""; bad=""
        for status in operational incident:test degraded_performance:test major_outage:test; do
            case "$status" in operational) glyph="✓" ;; incident:*) glyph="⚠" ;; degraded*) glyph="~" ;; *) glyph="✗" ;; esac
            printf '%s\n' "$status" >"$CC_STATUSLINE_SVC_CACHE"
            (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_HYPERLINKS=0 STATUSLINE_WIDTH=600 \
                bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
            name="theme-$theme-status-$status"
            actual=$(_rl_l2 "$out")
            rgb=$(tail -1 "$out" | perl -CS -ne \
                'print $1 if /\e\[38;2;([0-9]+;[0-9]+;[0-9]+)m[\x{2713}\x{26a0}~\x{2717}]/')
            if _has "$actual" "$glyph" && [ -n "$rgb" ]; then _rl_pass "$name"
            else _rl_fail "$name" "missing service glyph or color"; fi
            case "$status" in operational) good="$rgb" ;; incident:*) caution="$rgb" ;; major*) bad="$rgb" ;; esac
        done
        name="theme-$theme-status-colors"
        if [ "$good" != "$caution" ] && [ "$good" != "$bad" ] && [ "$caution" != "$bad" ]; then _rl_pass "$name"
        else _rl_fail "$name" "good/caution/bad foregrounds are not distinct"; fi
        # Future-reset fixture keeps the ahead-of-pace and on-pace alerts.
        (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=600 STATUSLINE_RL_SHARE=0 STATUSLINE_PACE=arrow \
            bash "$STATUSLINE" <"$FIXTURES/07-pace.json" >"$out" 2>"$err")
        actual=$(_rl_l2 "$out"); name="theme-$theme-pace-arrows"
        if _has "$actual" "↑" && _has "$actual" "→"; then _rl_pass "$name"
        else _rl_fail "$name" "pace arrows lost: $actual"; fi
        # The 7d bar at 50%: the marker is drawn, and where fill and track share
        # a glyph their colors must differ clearly (WCAG ratio, 2.5 floor).
        (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=600 STATUSLINE_RL_SHARE=0 \
            bash "$STATUSLINE" <"$FIXTURES/07-pace.json" >"$out" 2>"$err")
        name="theme-$theme-pace-marker"
        actual=$(tail -1 "$out" | perl -CS -Mutf8 -ne '
            sub lum { my @c = map { my $v = $_ / 255; $v <= .03928 ? $v/12.92 : (($v+.055)/1.055)**2.4 } @_;
                      .2126*$c[0] + .7152*$c[1] + .0722*$c[2] }
            s/^.*?7d//;
            my @cells;
            while (/\e\[38;2;(\d+);(\d+);(\d+)m([^\e\s\[\]\d])/g) { push @cells, [$4, lum($1,$2,$3)] }
            my $marks = grep { $_->[0] eq "\x{2503}" } @cells;
            my @bar = grep { $_->[0] ne "\x{2503}" } @cells;
            my ($f, $e) = @bar[0, 9];
            my ($hi, $lo) = sort { $b <=> $a } $f->[1], $e->[1];
            print $marks == 1 && ($f->[0] ne $e->[0] || ($hi+.05)/($lo+.05) >= 2.5) ? "ok" : "marks=$marks fill=@$f track=@$e";
        ' 2>&1)
        if [ "$actual" = ok ]; then _rl_pass "$name"
        else _rl_fail "$name" "marker missing or fill/track too similar: $actual"; fi
    done

    # Auto uses exactly the named palette in both resolved appearances.
    # The default alias and unknown names follow the same resolution as mono-auto.
    local appearance resolved family auto auto_base="$SCRATCH/auto-base"
    for family in tokyo mono; do
        for appearance in dark light; do
            case "$family-$appearance" in
                tokyo-dark) resolved=tokyo-night ;;
                tokyo-light) resolved=tokyo-day ;;
                *) resolved="$family-$appearance" ;;
            esac
            for layout in wide phone; do
                (cd "$SCRATCH" && CC_STATUSLINE_APPEARANCE="$appearance" STATUSLINE_THEME="$resolved" \
                    STATUSLINE_LAYOUT="$layout" bash "$STATUSLINE" <"$fixture" >"$auto_base" 2>"$err")
                (cd "$SCRATCH" && CC_STATUSLINE_APPEARANCE="$appearance" STATUSLINE_THEME="$family-auto" \
                    STATUSLINE_LAYOUT="$layout" bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
                if [ "$?" = 0 ] && [ ! -s "$err" ] && cmp -s "$out" "$auto_base"; then _rl_pass "theme-$family-auto-$appearance-$layout"
                else _rl_fail "theme-$family-auto-$appearance-$layout" "auto differs from $resolved"; fi
            done
            for auto in "$family-auto" default bogus; do
                [ "$family" = mono ] || [ "$auto" = "$family-auto" ] || continue
                actual=$(CC_STATUSLINE_APPEARANCE="$appearance" bash "$STATUSLINE" --resolve-theme "$auto" 2>"$err")
                if [ "$actual" = "$resolved" ] && [ ! -s "$err" ]; then _rl_pass "theme-resolve-$auto-$appearance"
                else _rl_fail "theme-resolve-$auto-$appearance" "wanted $resolved, got $actual"; fi
            done
        done
    done

    # Mono paints no surface, so its primary text must be the terminal's own
    # foreground: a fixed ink would vanish when OS and terminal disagree.
    local mono_l1
    for theme in mono-dark mono-light; do
        (cd "$SCRATCH" && STATUSLINE_THEME="$theme" STATUSLINE_WIDTH=600 STATUSLINE_LAYOUT=wide \
            bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
        mono_l1=$(head -1 "$out")
        if [ ! -s "$err" ] && _has "$mono_l1" $'\e[39m\e[1mTheme topic' \
            && ! _has "$mono_l1" $'\e[48;2;'; then _rl_pass "theme-$theme-terminal-foreground"
        else _rl_fail "theme-$theme-terminal-foreground" "topic is not default-foreground text on an unpainted line"; fi
    done

    # Held GPT context uses the theme's dim token in both layouts.
    local tr="$SCRATCH/theme-ctx.jsonl" snap dim layout raw
    for theme in $themes; do
        case "$theme" in
            classic) dim=$'\e[38;2;80;80;80m' ;;
            hue-dark) dim=$'\e[38;2;100;100;100m' ;;
            nord) dim=$'\e[38;2;96;106;128m' ;;
            phosphor) dim=$'\e[38;2;42;116;60m' ;;
            synthwave) dim=$'\e[38;2;107;91;133m' ;;
            tokyo-night|tokyo-auto) dim=$'\e[38;2;96;105;135m' ;;
            mono-dark|mono-auto|default) dim=$'\e[38;2;125;132;144m' ;;
            mono-light) dim=$'\e[38;2;102;107;117m' ;;
            lumen-dark) dim=$'\e[38;2;139;145;156m' ;;
            lumen-light) dim=$'\e[38;2;92;97;107m' ;;
            halo-dark) dim=$'\e[38;2;146;151;174m' ;;
            halo-light) dim=$'\e[38;2;95;100;119m' ;;
            tokyo-day) dim=$'\e[38;2;104;112;154m' ;;
            gruvbox) dim=$'\e[38;2;131;117;103m' ;;
            dracula) dim=$'\e[38;2;98;114;164m' ;;
            catppuccin) dim=$'\e[38;2;124;128;152m' ;;
        esac
        : >"$tr"; _ctx_asst "$tr" gpt-6.1-sol pos21
        snap="$SCRATCH/theme-$theme-ctx"
        (cd "$SCRATCH" && _ctx_json theme-ctx gpt-6.1-sol "$tr" 872000 pos21 \
            | STATUSLINE_THEME="$theme" STATUSLINE_GPT_LIMITS=1 STATUSLINE_GPT_FETCH=0 \
              CC_STATUSLINE_GPT_CACHE="$SCRATCH/no-theme-gpt" CC_STATUSLINE_CTX_CACHE="$snap" \
              bash "$STATUSLINE" >"$out" 2>"$err")
        for layout in wide phone; do
            (cd "$SCRATCH" && _ctx_json theme-ctx gpt-6.1-sol "$tr" 872000 zero \
                | STATUSLINE_THEME="$theme" STATUSLINE_LAYOUT="$layout" STATUSLINE_GPT_LIMITS=1 \
                  STATUSLINE_GPT_FETCH=0 CC_STATUSLINE_GPT_CACHE="$SCRATCH/no-theme-gpt" \
                  CC_STATUSLINE_CTX_CACHE="$snap" bash "$STATUSLINE" >"$out" 2>"$err")
            rc=$?; name="theme-$theme-context-dim-$layout"
            local fail_reasons=()
            _render_contract "$out" "$err" "$rc" 110
            raw=$(tail -1 "$out")
            if [ "${#fail_reasons[@]}" -gt 0 ]; then _rl_fail "$name" "${fail_reasons[*]}"
            elif _has "$raw" "${dim}21%"; then _rl_pass "$name"
            else _rl_fail "$name" "held context lost its dim color"; fi
        done
    done

    # Override-file access is exclusive to the two project-hue themes.
    local bin="$SCRATCH/theme-bin" real_jq
    real_jq=$(command -v jq); mkdir -p "$bin"
    cat >"$bin/jq" <<'JQ'
#!/usr/bin/env bash
for arg in "$@"; do
    case "$arg" in */statusline-color-overrides.json) printf 'read\n' >>"$THEME_READ_LOG" ;; esac
done
exec "$THEME_REAL_JQ" "$@"
JQ
    chmod +x "$bin/jq"
    printf '{}\n' >"$HOME/.claude/statusline-color-overrides.json"
    for theme in $themes; do
        : >"$SCRATCH/theme-reads"
        (cd "$SCRATCH" && PATH="$bin:$PATH" THEME_REAL_JQ="$real_jq" THEME_READ_LOG="$SCRATCH/theme-reads" \
            STATUSLINE_THEME="$theme" bash "$STATUSLINE" <"$fixture" >"$out" 2>"$err")
        name="theme-$theme-override-read"
        case "$theme" in
            classic|hue-dark) if [ -s "$SCRATCH/theme-reads" ]; then _rl_pass "$name"; else _rl_fail "$name" "override read missing"; fi ;;
            *) if [ -s "$SCRATCH/theme-reads" ]; then _rl_fail "$name" "fixed palette read project overrides"; else _rl_pass "$name"; fi ;;
        esac
    done
}

# The baseline and theme suites share no mutable state: each child initializes
# its own HOME, config, cache seams and scratch tree through this same harness.
# Run them together so full identity/semantic coverage fits the CI time budget.
if [ "${STATUSLINE_TEST_SCOPE:-}" = "" ] && [ "${STATUSLINE_TEST_THEMES_FULL:-0}" != 1 ]; then
    STATUSLINE_TEST_SCOPE=base bash "$0" >"$SCRATCH/base.log" 2>&1 &
    BASE_PID=$!
    STATUSLINE_TEST_SCOPE=themes bash "$0" >"$SCRATCH/themes.log" 2>&1 &
    THEMES_PID=$!
    BASE_RC=0; THEMES_RC=0
    wait "$BASE_PID" || BASE_RC=$?
    wait "$THEMES_PID" || THEMES_RC=$?
    cat "$SCRATCH/base.log" "$SCRATCH/themes.log"
    read -r BASE_PASS BASE_FAIL < <(awk '/^[0-9]+ passed, [0-9]+ failed$/ {p=$1;f=$3} END{print p+0,f+0}' "$SCRATCH/base.log")
    read -r THEMES_PASS THEMES_FAIL < <(awk '/^[0-9]+ passed, [0-9]+ failed$/ {p=$1;f=$3} END{print p+0,f+0}' "$SCRATCH/themes.log")
    printf '%d passed, %d failed (combined)\n' "$((BASE_PASS+THEMES_PASS))" "$((BASE_FAIL+THEMES_FAIL))"
    [ "$BASE_RC" = 0 ] && [ "$THEMES_RC" = 0 ] && [ "$((BASE_FAIL+THEMES_FAIL))" = 0 ]
    exit $?
fi

# Packaged chooser behavior and renderer precedence, with isolated config.
theme_chooser_tests() {
    printf '\ntheme chooser tests\n'
    local d="$SCRATCH/chooser" chooser_home cfg out err rc actual base
    chooser_home="$d/home"; cfg="$d/xdg"; out="$d/out"; err="$d/err"; base="$d/base"
    local CC_STATUSLINE_RL_KEY="" CC_STATUSLINE_RL_CACHE="$d/render.rl"
    export CC_STATUSLINE_RL_KEY CC_STATUSLINE_RL_CACHE
    mkdir -p "$chooser_home/.claude" "$cfg" "$d/tmp"
    local chooser="$REPO_DIR/cc-statusline-theme" file="$cfg/cc-statusline/theme"
    _choose() {
        HOME="$chooser_home" XDG_CONFIG_HOME="$cfg" TMPDIR="$d/tmp" CC_STATUSLINE_DEV_DIR="$REPO_DIR" \
            "$chooser" "$@" >"$out" 2>"$err"
        rc=$?
    }
    _choose current
    if [ "$rc" = 0 ] && [ "$(cat "$out")" = 'mono-auto (now: dark) (default)' ]; then _rl_pass chooser-current-default
    else _rl_fail chooser-current-default "unexpected current selection"; fi
    _choose set nord
    if [ "$rc" = 0 ] && [ "$(cat "$file")" = nord ]; then _rl_pass chooser-set
    else _rl_fail chooser-set "valid theme not saved"; fi
    _choose current
    if [ "$(cat "$out")" = 'nord (file)' ]; then _rl_pass chooser-current-file
    else _rl_fail chooser-current-file "saved source not reported"; fi
    _choose list
    if [ "$(wc -l <"$out" | tr -d ' ')" = 19 ] && _has "$(cat "$out")" '● nord (current)'; then _rl_pass chooser-list
    else _rl_fail chooser-list "theme list or current marker wrong"; fi
    STATUSLINE_THEME=dracula _choose current
    if [ "$(cat "$out")" = 'dracula (env)' ]; then _rl_pass chooser-current-env
    else _rl_fail chooser-current-env "environment did not win"; fi
    STATUSLINE_THEME=bogus _choose current
    if [ "$(cat "$out")" = 'mono-auto (now: dark) (env)' ]; then _rl_pass chooser-unknown-env
    else _rl_fail chooser-unknown-env "invalid environment did not select default"; fi
    _choose set bogus
    if [ "$rc" -ne 0 ] && [ "$(cat "$file")" = nord ]; then _rl_pass chooser-invalid
    else _rl_fail chooser-invalid "invalid choice accepted or changed saved theme"; fi
    local mode
    mode=$(perl -e 'printf "%o", (stat($ARGV[0]))[2] & 0777' "$file")
    if [ "$mode" = 600 ]; then _rl_pass chooser-file-mode; else _rl_fail chooser-file-mode "saved file mode is $mode"; fi

    # Failed atomic rename leaves the old file intact and no temporary file.
    local failbin="$d/failbin"
    mkdir -p "$failbin"
    printf '#!/bin/sh\nexit 1\n' >"$failbin/mv"; chmod +x "$failbin/mv"
    PATH="$failbin:$PATH" _choose set dracula
    if [ "$rc" -ne 0 ] && [ "$(cat "$file")" = nord ] && ! compgen -G "$cfg/cc-statusline/.theme.*" >/dev/null; then _rl_pass chooser-atomic-failure
    else _rl_fail chooser-atomic-failure "failed rename changed file or left temporary state"; fi

    # Real previews use scratch HOME/cache/fetch seams, including under C locale.
    _choose preview
    if [ "$rc" = 0 ] && [ ! -s "$err" ] && [ "$(wc -l <"$out" | tr -d ' ')" = 57 ] \
        && ! compgen -G "$d/tmp/cc-statusline-preview.*" >/dev/null; then _rl_pass chooser-preview-all
    else _rl_fail chooser-preview-all "preview contract or cleanup failed: $(head -1 "$err")"; fi
    _choose preview nord
    if [ "$rc" = 0 ] && [ "$(wc -l <"$out" | tr -d ' ')" = 3 ] && _has "$(cat "$out" | _strip_ansi)" "code/my-project"; then _rl_pass chooser-preview-one
    else _rl_fail chooser-preview-one "single preview failed"; fi
    local sentinel="$d/sentinel" sentinel_dir sentinel_bad=0 fake_fetch="$d/sentinel-fetch"
    mkdir -p "$sentinel/home" "$sentinel/xdg" "$sentinel/runtime"
    printf '#!/bin/sh\nprintf "unexpected\\n" >"$CHOOSER_SENTINEL_MARKER"\n' >"$fake_fetch"; chmod +x "$fake_fetch"
    local -a sentinel_env=("HOME=$sentinel/home" "XDG_CONFIG_HOME=$sentinel/xdg"
        "XDG_RUNTIME_DIR=$sentinel/runtime" "TMPDIR=$d/tmp" "CC_STATUSLINE_DEV_DIR=$REPO_DIR"
        "CHOOSER_SENTINEL_MARKER=$sentinel/home/unexpected-fetch"
        "CC_STATUSLINE_CTX_CACHE=$sentinel/runtime/ctx" "CC_STATUSLINE_TITLE_CACHE=$sentinel/runtime/title")
    local cache_key
    for cache_key in SVC CODEX_SVC GH RL GPT GPT_CREDITS UPDATE; do
        sentinel_env+=("CC_STATUSLINE_${cache_key}_CACHE=$sentinel/runtime/$cache_key"
            "CC_STATUSLINE_${cache_key}_FETCH=$fake_fetch")
    done
    env "${sentinel_env[@]}" "$chooser" preview nord >"$out" 2>"$err"
    rc=$?
    for sentinel_dir in home xdg runtime; do
        [ -z "$(ls -A "$sentinel/$sentinel_dir")" ] || sentinel_bad=1
    done
    if [ "$rc" = 0 ] && [ "$sentinel_bad" = 0 ] && [ ! -s "$err" ]; then _rl_pass chooser-preview-sentinel
    else _rl_fail chooser-preview-sentinel "preview touched caller HOME/config/caches or spawned a fetcher"; fi
    _choose preview bogus
    if [ "$rc" -ne 0 ]; then _rl_pass chooser-preview-invalid; else _rl_fail chooser-preview-invalid "invalid preview accepted"; fi

    # File first-line/whitespace handling and env precedence match the renderer.
    _theme_saved_render() {
        (cd "$SCRATCH" && XDG_CONFIG_HOME="$cfg" STATUSLINE_WIDTH=130 STATUSLINE_LAYOUT=wide \
            bash "$STATUSLINE" <"$FIXTURES/01-happy-path.json" >"$out" 2>"$err")
    }
    STATUSLINE_THEME=nord _theme_saved_render; cp "$out" "$base"
    printf '  nord \t\ninvalid-second-line\n' >"$file"
    _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-file-whitespace; else _rl_fail theme-file-whitespace "file and explicit theme differ"; fi
    STATUSLINE_THEME=default _theme_saved_render; cp "$out" "$base"
    STATUSLINE_THEME=bogus _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-env-unknown-beats-file; else _rl_fail theme-env-unknown-beats-file "unknown env did not override file"; fi
    STATUSLINE_THEME='' _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-env-empty-beats-file; else _rl_fail theme-env-empty-beats-file "empty env did not override file"; fi
    printf 'bogus\n' >"$file"; _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-file-garbage; else _rl_fail theme-file-garbage "garbage file did not select default"; fi
    printf '\033[31mnord\n' >"$file"; _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-file-control-bytes; else _rl_fail theme-file-control-bytes "control bytes selected a theme"; fi
    STATUSLINE_THEME=mono-auto _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-default-alias; else _rl_fail theme-default-alias "default differs from mono-auto"; fi
    rm -f "$file"
    mkdir -p "$HOME/.claude"
    printf '{}\n' >"$HOME/.claude/statusline-color-overrides.json"
    STATUSLINE_THEME=classic _theme_saved_render; cp "$out" "$d/classic-base"
    _theme_saved_render
    if cmp -s "$out" "$d/classic-base"; then _rl_pass theme-classic-migration
    else _rl_fail theme-classic-migration "existing overrides did not retain Classic"; fi
    STATUSLINE_THEME=default _theme_saved_render
    if cmp -s "$out" "$base"; then _rl_pass theme-explicit-default-beats-migration
    else _rl_fail theme-explicit-default-beats-migration "explicit alias did not override migration"; fi
    printf 'nord\n' >"$file"
    _theme_saved_render
    STATUSLINE_THEME=nord _theme_saved_render; cp "$out" "$d/nord-base"
    _theme_saved_render
    if cmp -s "$out" "$d/nord-base"; then _rl_pass theme-explicit-file-beats-migration
    else _rl_fail theme-explicit-file-beats-migration "file did not override migration"; fi
    rm -f "$HOME/.claude/statusline-color-overrides.json"
    printf '{}\n' >"$chooser_home/.claude/statusline-color-overrides.json"
    rm -f "$file"
    _choose current
    if [ "$(cat "$out")" = 'classic (default: overrides file)' ]; then _rl_pass chooser-classic-migration
    else _rl_fail chooser-classic-migration "migration source not reported"; fi
    STATUSLINE_THEME=default _choose current
    if [ "$(cat "$out")" = 'mono-auto (now: dark) (env)' ]; then _rl_pass chooser-explicit-default
    else _rl_fail chooser-explicit-default "explicit alias did not win"; fi
    rm -f "$chooser_home/.claude/statusline-color-overrides.json"
    CC_STATUSLINE_APPEARANCE=light _choose current
    if [ "$(cat "$out")" = 'mono-auto (now: light) (default)' ]; then _rl_pass chooser-auto-day
    else _rl_fail chooser-auto-day "auto resolved variant not reported"; fi
    CC_STATUSLINE_APPEARANCE=light STATUSLINE_THEME=tokyo-auto _choose current
    if [ "$(cat "$out")" = 'tokyo-auto (now: day) (env)' ]; then _rl_pass chooser-tokyo-auto-day
    else _rl_fail chooser-tokyo-auto-day "explicit tokyo-auto variant not reported"; fi
    # A saved tokyo-auto predates the Mono default and must keep applying.
    printf 'tokyo-auto\n' >"$file"
    _choose current
    if [ "$(cat "$out")" = 'tokyo-auto (now: night) (file)' ]; then _rl_pass chooser-saved-tokyo-auto
    else _rl_fail chooser-saved-tokyo-auto "saved tokyo-auto was not kept"; fi
    printf 'nord\n' >"$file"
    _choose reset
    if [ "$rc" = 0 ] && [ ! -e "$file" ]; then _rl_pass chooser-reset; else _rl_fail chooser-reset "saved theme not removed"; fi
    _choose --help
    if [ "$rc" = 0 ] && _has "$(cat "$out")" 'Usage:'; then _rl_pass chooser-help; else _rl_fail chooser-help "help failed"; fi
    printf '{"statusLine":{"command":"STATUSLINE_THEME=dracula cc-statusline"}}\n' >"$chooser_home/.claude/settings.json"
    _choose set nord
    if [ "$rc" = 0 ] && _has "$(cat "$err")" 'overrides the saved theme'; then _rl_pass chooser-settings-warning
    else _rl_fail chooser-settings-warning "settings override warning absent"; fi
    STATUSLINE_THEME=nord _choose current
    if [ "$(cat "$out")" = 'dracula (settings)' ]; then _rl_pass chooser-current-settings
    else _rl_fail chooser-current-settings "settings did not override shell env/file"; fi
    _choose list
    if _has "$(cat "$out")" '● dracula (current)'; then _rl_pass chooser-list-settings
    else _rl_fail chooser-list-settings "settings theme not marked"; fi
    _choose set nord
    if _has "$(cat "$out")" 'will not apply until STATUSLINE_THEME is removed'; then _rl_pass chooser-save-overridden
    else _rl_fail chooser-save-overridden "override apply warning absent"; fi
    printf '{"statusLine":{"command":"env STATUSLINE_THEME=bogus cc-statusline"}}\n' >"$chooser_home/.claude/settings.json"
    _choose current
    if [ "$(cat "$out")" = 'mono-auto (now: dark) (settings)' ]; then _rl_pass chooser-current-settings-unknown
    else _rl_fail chooser-current-settings-unknown "invalid settings did not choose default"; fi
    jq -n --arg command "env STATUSLINE_THEME='tokyo-night' cc-statusline" '{statusLine:{command:$command}}' >"$chooser_home/.claude/settings.json"
    _choose current
    if [ "$(cat "$out")" = 'tokyo-night (settings)' ]; then _rl_pass chooser-current-settings-quoted
    else _rl_fail chooser-current-settings-quoted "quoted setting was not parsed"; fi
    jq -n --arg command 'echo "STATUSLINE_THEME=dracula"' '{statusLine:{command:$command}}' >"$chooser_home/.claude/settings.json"
    _choose current
    if [ "$(cat "$out")" = 'nord (file)' ]; then _rl_pass chooser-current-settings-not-assignment
    else _rl_fail chooser-current-settings-not-assignment "quoted command text treated as assignment"; fi
    jq -n --arg command 'STATUSLINE_THEME=$(touch NEVER_EXECUTE_SETTINGS) cc-statusline' '{statusLine:{command:$command}}' >"$chooser_home/.claude/settings.json"
    _choose current
    if [ "$(cat "$out")" = 'mono-auto (now: dark) (settings)' ] && [ ! -e "$SCRATCH/NEVER_EXECUTE_SETTINGS" ]; then _rl_pass chooser-current-settings-no-eval
    else _rl_fail chooser-current-settings-no-eval "settings command was executed or expanded"; fi
    printf '{"statusLine":{"command":"cc-statusline","refreshInterval":120}}\n' >"$chooser_home/.claude/settings.json"
    _choose set nord
    if _has "$(cat "$out")" 'within 120s in idle ones'; then _rl_pass chooser-save-timing
    else _rl_fail chooser-save-timing "refresh interval absent from save message"; fi
    _choose reset
    if _has "$(cat "$out")" 'within 120s in idle ones'; then _rl_pass chooser-reset-timing
    else _rl_fail chooser-reset-timing "refresh interval absent from reset message"; fi
    : >"$chooser_home/.claude/settings.json"
    _choose set nord
    if _has "$(cat "$out")" 'idle sessions update on your next message'; then _rl_pass chooser-save-no-refresh
    else _rl_fail chooser-save-no-refresh "missing-interval timing wrong"; fi
    _choose reset
    if _has "$(cat "$out")" 'idle sessions update on your next message'; then _rl_pass chooser-reset-no-refresh
    else _rl_fail chooser-reset-no-refresh "missing-interval reset timing wrong"; fi
    _choose set nord

    # Exercise the fzf route with a controlled selection, no terminal needed.
    local fzfbin="$d/fzfbin"
    mkdir -p "$fzfbin"
    cat >"$fzfbin/fzf" <<'FZF'
#!/bin/sh
case " $* " in *" --filter= "*) [ "${CHOOSER_FZF_NO_BIND:-0}" = 1 ] && exit 2; exit 1 ;; esac
printf '%s\n' "$@" >"$CHOOSER_FZF_ARGS"
cat >"$CHOOSER_FZF_INPUT"
printf 'dracula\t● dracula (current)\n'
FZF
    chmod +x "$fzfbin/fzf"
    CHOOSER_FZF_ARGS="$d/fzf.args" CHOOSER_FZF_INPUT="$d/fzf.input" PATH="$fzfbin:$PATH" _choose
    if [ "$rc" = 0 ] && [ "$(cat "$file")" = dracula ]; then _rl_pass chooser-fzf
    else _rl_fail chooser-fzf "fzf selection not saved"; fi

    local fzf_args
    fzf_args=$(cat "$d/fzf.args")
    if _has "$fzf_args" '--layout=reverse' && _has "$fzf_args" '--preview-window=down,2,border-top,noinfo' \
        && _has "$fzf_args" '--fzf-preview {1}'; then _rl_pass chooser-fzf-stacked-panes
    else _rl_fail chooser-fzf-stacked-panes "list/preview layout arguments wrong"; fi
    if _has "$fzf_args" 'Current: nord (file)' && _has "$fzf_args" '--bind=load:pos(3)' \
        && _has "$(cat "$d/fzf.input")" '● nord (current)' && _has "$fzf_args" 'CC_STATUSLINE_APPEARANCE=dark'; then _rl_pass chooser-fzf-current-marker
    else _rl_fail chooser-fzf-current-marker "current marker/header/initial position wrong"; fi
    CHOOSER_FZF_NO_BIND=1 CHOOSER_FZF_ARGS="$d/fzf.args" CHOOSER_FZF_INPUT="$d/fzf.input" PATH="$fzfbin:$PATH" _choose
    if [ "$rc" = 0 ] && ! _has "$(cat "$d/fzf.args")" '--bind='; then _rl_pass chooser-fzf-older-binding
    else _rl_fail chooser-fzf-older-binding "unsupported initial-position binding did not degrade"; fi
    printf '{"statusLine":{"command":"STATUSLINE_THEME=dracula cc-statusline"}}\n' >"$chooser_home/.claude/settings.json"
    FZF_PREVIEW_COLUMNS=130 COLUMNS=40 _choose --fzf-preview nord
    : >"$chooser_home/.claude/settings.json"
    local fail_reasons=() canonical="$d/fzf-canonical"
    # fzf gets two records with one separator and no final blank row. Append
    # a newline only for the regular file-based two-line width contract.
    [ "$(wc -l <"$out" | tr -d ' ')" = 1 ] || fail_reasons+=("unexpected preview line endings")
    printf '%s\n' "$(cat "$out")" >"$canonical"
    _render_contract "$canonical" "$err" "$rc" 129
    if [ "${#fail_reasons[@]}" -eq 0 ] && _has "$(_rl_l2 "$canonical")" 'Claude Opus 4.6'; then
        _rl_pass chooser-fzf-two-row-wide-preview
    else _rl_fail chooser-fzf-two-row-wide-preview "preview heading, width source or render contract wrong: ${fail_reasons[*]}"; fi

    local titledev="$d/title-dev"
    mkdir -p "$titledev"
    cat >"$titledev/statusline.sh" <<'TITLE'
#!/usr/bin/env bash
if [ "${1:-}" != --list-themes ]; then
    printf '%s\n' "${STATUSLINE_TAB_TITLE:-unset}" >"$CHOOSER_TITLE_LOG"
    printf '%s:%s:%s\n' "${GIT_CONFIG_COUNT:-unset}" "${GIT_CONFIG_KEY_0:-unset}" "${GIT_CONFIG_VALUE_0:-unset}" >"$CHOOSER_MONITOR_LOG"
fi
exec bash "$CHOOSER_REAL_RENDERER" "$@"
TITLE
    chmod +x "$titledev/statusline.sh"
    HOME="$chooser_home" XDG_CONFIG_HOME="$cfg" TMPDIR="$d/tmp" CC_STATUSLINE_DEV_DIR="$titledev" \
        CHOOSER_TITLE_LOG="$d/title-flag" CHOOSER_MONITOR_LOG="$d/monitor-flag" CHOOSER_REAL_RENDERER="$STATUSLINE" \
        "$chooser" --fzf-preview nord >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ "$(cat "$d/title-flag")" = 0 ] && [ ! -s "$err" ]; then _rl_pass chooser-preview-no-tab-title
    else _rl_fail chooser-preview-no-tab-title "preview did not suppress the terminal title write"; fi

    if [ "$(cat "$d/monitor-flag")" = '1:core.fsmonitor:false' ]; then _rl_pass chooser-preview-no-fsmonitor
    else _rl_fail chooser-preview-no-fsmonitor "preview did not disable the Git filesystem monitor"; fi

    # A PATH containing only existing dependencies forces the numbered menu.
    local menubin="$d/menubin" cmd real
    mkdir -p "$menubin"
    for cmd in bash jq perl git dirname basename cat mktemp mkdir rm mv timeout date cksum cut awk head grep wc tr; do
        real=$(command -v "$cmd") || continue
        ln -s "$real" "$menubin/$cmd"
    done
    PATH="$menubin" _choose <<< '3'
    if [ "$rc" = 0 ] && [ "$(cat "$file")" = nord ] && _has "$(cat "$out")" 'Current: dracula (file)' \
        && _has "$(cat "$out")" '● dracula (current)'; then _rl_pass chooser-numbered-menu
    else _rl_fail chooser-numbered-menu "numbered selection not saved"; fi

    # Both explicit dev override and the dev-dir file resolve the renderer.
    printf '%s\n' "$REPO_DIR" >"$cfg/cc-statusline/dev-dir"
    HOME="$chooser_home" XDG_CONFIG_HOME="$cfg" CC_STATUSLINE_DEV_DIR='' "$chooser" current >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ "$(cat "$out")" = 'nord (file)' ]; then _rl_pass chooser-dev-file
    else _rl_fail chooser-dev-file "dev-dir file resolution failed"; fi
    local dev="$d/mock-dev"
    mkdir -p "$dev"
    printf '#!/bin/sh\nprintf "default\\nnord\\n"\n' >"$dev/statusline.sh"; chmod +x "$dev/statusline.sh"
    printf '%s\n' "$dev" >"$cfg/cc-statusline/dev-dir"
    HOME="$chooser_home" XDG_CONFIG_HOME="$cfg" CC_STATUSLINE_DEV_DIR='' "$chooser" list >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ "$(wc -l <"$out" | tr -d ' ')" = 2 ]; then _rl_pass chooser-dev-renderer-names
    else _rl_fail chooser-dev-renderer-names "chooser did not use selected renderer's names"; fi
    printf '%s\ngarbage\n' "$dev" >"$cfg/cc-statusline/dev-dir"
    HOME="$chooser_home" XDG_CONFIG_HOME="$cfg" CC_STATUSLINE_DEV_DIR='' "$chooser" list >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ "$(wc -l <"$out" | tr -d ' ')" = 19 ]; then _rl_pass chooser-dev-file-multiline
    else _rl_fail chooser-dev-file-multiline "malformed dev-dir differs from brew wrapper fallback"; fi
    # A dev override can point at a renderer older than Mono: the chooser then
    # reports that renderer's default, including for an unsupported mono-auto.
    local old="$d/old-dev" old_cfg="$d/old-xdg" choice
    mkdir -p "$old" "$old_cfg"
    cat >"$old/statusline.sh" <<'OLD'
#!/bin/sh
if [ "$1" = --resolve-theme ]; then echo tokyo-night; exit 0; fi
printf 'tokyo-night\ntokyo-day\ntokyo-auto\ndefault\n'
OLD
    chmod +x "$old/statusline.sh"
    for choice in unset default mono-auto; do
        if [ "$choice" = unset ]; then
            HOME="$chooser_home" XDG_CONFIG_HOME="$old_cfg" CC_STATUSLINE_DEV_DIR="$old" \
                "$chooser" current >"$out" 2>"$err"; rc=$?; actual='tokyo-auto (now: night) (default)'
        else
            HOME="$chooser_home" XDG_CONFIG_HOME="$old_cfg" CC_STATUSLINE_DEV_DIR="$old" STATUSLINE_THEME="$choice" \
                "$chooser" current >"$out" 2>"$err"; rc=$?; actual='tokyo-auto (now: night) (env)'
        fi
        if [ "$rc" = 0 ] && [ "$(cat "$out")" = "$actual" ]; then _rl_pass "chooser-old-renderer-$choice"
        else _rl_fail "chooser-old-renderer-$choice" "wanted $actual, got $(cat "$out")"; fi
    done

    # Exercise the installer archive flow using the exact working-tree scripts
    # in a disposable checkout. No host install or release tags are involved.
    local repo="$d/install-repo" prefix="$d/install-prefix" git_home="$d/git-home"
    mkdir -p "$repo" "$git_home"
    cp "$REPO_DIR"/*.sh "$REPO_DIR/cc-statusline-theme" "$REPO_DIR/VERSION" "$repo/"
    HOME="$git_home" git -C "$repo" init -q 2>/dev/null
    HOME="$git_home" git -C "$repo" add .
    HOME="$git_home" git -C "$repo" -c user.name=Test -c user.email=test@example.com commit -qm fixture
    HOME="$git_home" CC_STATUSLINE_PREFIX="$prefix" bash "$repo/install.sh" >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ -x "$prefix/cc-statusline-theme" ]; then _rl_pass chooser-install
    else _rl_fail chooser-install "installer did not package chooser: $(head -1 "$err")"; fi
    HOME="$chooser_home" XDG_CONFIG_HOME="$d/install-config" CC_STATUSLINE_DEV_DIR='' "$prefix/cc-statusline-theme" current >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ "$(cat "$out")" = 'mono-auto (now: dark) (default)' ]; then _rl_pass chooser-installed-sibling
    else _rl_fail chooser-installed-sibling "installed chooser cannot resolve sibling renderer"; fi
    # An older archived HEAD without the chooser must still install successfully.
    HOME="$git_home" git -C "$repo" rm -q --cached cc-statusline-theme
    HOME="$git_home" git -C "$repo" -c user.name=Test -c user.email=test@example.com commit -qm older-fixture
    HOME="$git_home" CC_STATUSLINE_PREFIX="$prefix" bash "$repo/install.sh" >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ ! -e "$prefix/cc-statusline-theme" ]; then _rl_pass chooser-install-old-head
    else _rl_fail chooser-install-old-head "older archive failed or retained incompatible chooser: $(head -1 "$err")"; fi
    HOME="$git_home" CC_STATUSLINE_PREFIX="$prefix" bash "$repo/install.sh" --uninstall >"$out" 2>"$err"
    if [ "$?" = 0 ] && [ ! -e "$prefix" ]; then _rl_pass chooser-uninstall
    else _rl_fail chooser-uninstall "installer did not remove prefix"; fi
}

if [ ! -d "$FIXTURES" ]; then
    printf 'error: fixtures dir not found: %s\n' "$FIXTURES" >&2
    exit 2
fi

printf 'cc-statusline test harness (SAFE_WIDTH=%s)\n' "$SAFE_WIDTH"
printf '%s\n' "------------------------------------------------------------"

shopt -s nullglob
if [ "${STATUSLINE_TEST_THEMES_FULL:-0}" != 1 ] && [ "${STATUSLINE_TEST_SCOPE:-}" != themes ]; then
for f in "$FIXTURES"/*.json; do
    run_one "$f"
done

rate_limit_cache_tests
gpt_rate_limit_tests
pace_marker_tests
phone_layout_tests
phone_truncation_tests
phone_gap_tests
github_status_tests
session_name_tests
peer_tests
env_hardening_tests
effort_tests
update_check_tests
cache_timer_tests
context_hold_tests
ctx_export_tests
ctx_pair_tests
ccswap_badge_tests
proxied_model_tests
fi
if [ "${STATUSLINE_TEST_SCOPE:-}" != base ]; then
classic_golden_tests
appearance_tests
synthwave_cell_tests
theme_right_contrast_tests
theme_tests
theme_chooser_tests
fi

printf '%s\n' "------------------------------------------------------------"
printf '%d passed, %d failed\n' "$pass" "$fail"

if [ "$fail" -gt 0 ]; then
    exit 1
fi
exit 0
