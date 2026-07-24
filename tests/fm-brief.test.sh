#!/usr/bin/env bash
# Behavior tests for bin/fm-brief.sh.
#
# Regression coverage for the heredoc-in-command-substitution parse bug
# (issues #166 and #1000). A `VAR=$(cat <<EOF ... EOF)` body is scanned by
# bash 3.2 for the closing `)` of the command substitution WITHOUT any
# understanding of heredocs, so an odd number of `'` or `"` anywhere in that
# body - an ordinary possessive such as "firstmate's" - is read as an opening
# quote and swallows the rest of the file. `bash -n` then fails on the whole
# script, not just the affected block. Quoting the delimiter (`<<'EOF'`) does
# not help; a plain `cat > file <<EOF` outside `$(...)` is unaffected.
#
# Two facts made this ship twice, and both are guarded below:
#
#   1. Modern bash (4.x/5.x) parses the construct fine, so a `bash -n` run on
#      a Linux CI image proves nothing about the interpreter most users have.
#      `#!/usr/bin/env bash` resolves to 3.2.57 on stock macOS.
#   2. The scout path `exit`s before bash reads as far as the ship-mode
#      heredocs, and bash parses scripts incrementally, so the break is latent
#      until someone scaffolds a ship task.
#
# Guarding the wording alone (#166 pinned one apostrophe phrase) left the trap
# armed for the next contributor, which is exactly how #1000 happened. The
# actual fix unnests fm-brief.sh's heredocs from command substitutions. The
# scanner below is only a partial backstop for common plain reintroductions:
# direct `VAR=$(cat <<EOF` forms, quoted delimiters, multi-line `$(` openers,
# and quoted-parenthesis evasion. It does not parse grouping, arithmetic,
# subshell, or case-pattern parentheses. CI's macos-stock-bash job runs the
# authoritative real bash 3.2 parse for the full class.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-brief)
BRIEF_HOME="$TMP_ROOT/home"
mkdir -p "$BRIEF_HOME/data"

# The script must parse under the bash running this suite. Necessary but NOT
# sufficient: on a modern bash this passes even while the script is unusable
# on stock macOS. test_parses_under_legacy_bash is the one that catches that.
test_script_parses() {
  local out rc
  out=$(bash -n "$ROOT/bin/fm-brief.sh" 2>&1); rc=$?
  expect_code 0 "$rc" "bash -n bin/fm-brief.sh must parse cleanly (got: $out)"
  [ -z "$out" ] || fail "bash -n bin/fm-brief.sh emitted unexpected output: $out"
  pass "fm-brief.sh: bash -n succeeds"
}

# Echo the path to a bash 3.x interpreter, or return 1 if this machine has
# none. FM_TEST_LEGACY_BASH lets an operator point at one explicitly.
find_legacy_bash() {
  local candidate
  for candidate in "${FM_TEST_LEGACY_BASH:-}" /bin/bash /usr/bin/bash; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    case "$("$candidate" --version 2>/dev/null | head -1)" in
      *"version 3."*) printf '%s\n' "$candidate"; return 0 ;;
    esac
  done
  return 1
}

# The authoritative guard: parse bin/fm-brief.sh with a real bash 3.x. This is
# the check that fails on the unfixed script, and it is what the whole bug class
# comes down to. Linux CI images ship bash 5 only, so this reports honestly
# rather than passing silently there; CI's macos-stock-bash job runs the real
# 3.2.57 parse over bin/, while the partial scanner below catches common plain
# reintroductions on every platform.
test_parses_under_legacy_bash() {
  local legacy out rc version
  if ! legacy=$(find_legacy_bash); then
    pass "fm-brief.sh: no bash 3.x here; partial scanner runs locally and CI macos-stock-bash is authoritative"
    return 0
  fi
  version=$("$legacy" --version 2>/dev/null | head -1)
  out=$("$legacy" -n "$ROOT/bin/fm-brief.sh" 2>&1); rc=$?
  expect_code 0 "$rc" \
    "bin/fm-brief.sh must parse under legacy bash ($legacy: $version) - got: $out"
  [ -z "$out" ] || fail "legacy bash -n emitted unexpected output: $out"
  pass "fm-brief.sh: parses under legacy bash ($legacy)"
}

# Write the partial plain-form scanner to $1. It catches direct
# `VAR=$(cat <<EOF` forms, quoted delimiters, multi-line `$(` openers, and
# quoted-parenthesis evasion. A line-oriented depth counter cannot distinguish
# a substitution-closing `)` from grouping, arithmetic, subshell, or
# case-pattern parentheses, so CI's macos-stock-bash job is authoritative.
# Heredoc bodies are tracked and skipped so prose can never sway the result,
# and full-line comments are ignored so this file and fm-brief.sh may describe
# the bad construct in words. Backticked substitutions are deliberately not
# flagged: bash 3.2 parses a heredoc inside `` ` ` `` correctly.
write_plain_cmdsub_heredoc_scanner() {
  cat > "$1" <<'AWK'
BEGIN { depth = 0; quote[0] = ""; hd = ""; bad = 0 }
{
  if (hd != "") {
    t = $0
    sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t)
    if (t == hd) hd = ""
    next
  }
  if ($0 ~ /^[ \t]*#/) next
  line = $0; n = length(line); i = 1; pending = ""
  while (i <= n) {
    c = substr(line, i, 1)
    if (quote[depth] == "'") {
      if (c == "'") quote[depth] = ""
      i++; continue
    }
    if (c == "\\") { i += 2; continue }
    if (quote[depth] == "\"") {
      if (c == "\"") { quote[depth] = ""; i++; continue }
      if (substr(line, i, 2) == "$(") {
        depth++; quote[depth] = ""; i += 2; continue
      }
      i++; continue
    }
    if (c == "'") { quote[depth] = "'"; i++; continue }
    if (c == "\"") { quote[depth] = "\""; i++; continue }
    if (substr(line, i, 2) == "$(") {
      depth++; quote[depth] = ""; i += 2; continue
    }
    if (c == ")") {
      if (depth > 0) { delete quote[depth]; depth-- }
      i++; continue
    }
    if (substr(line, i, 3) == "<<<") { i += 3; continue }
    if (substr(line, i, 2) == "<<") {
      if (depth > 0) { bad = 1; printf "%s:%d: %s\n", FILENAME, FNR, $0 }
      rest = substr(line, i + 2)
      sub(/^-/, "", rest); sub(/^[ \t]+/, "", rest)
      d = ""
      if (match(rest, /^"[^"]*"/)) d = substr(rest, RSTART + 1, RLENGTH - 2)
      else if (match(rest, /^'[^']*'/)) d = substr(rest, RSTART + 1, RLENGTH - 2)
      else if (match(rest, /^[A-Za-z_][A-Za-z0-9_]*/)) d = substr(rest, RSTART, RLENGTH)
      if (d != "") pending = d
      i += 2; continue
    }
    i++
  }
  if (pending != "") hd = pending
}
END { exit (bad ? 1 : 0) }
AWK
}

# The partial scanner is only trustworthy within its stated scope, so every
# run checks covered bad forms and known-good forms before it is believed.
test_plain_cmdsub_heredoc_scanner_is_calibrated() {
  local dir scanner f out
  dir="$TMP_ROOT/scanner-calibration"
  mkdir -p "$dir"
  scanner="$dir/scan.awk"
  write_plain_cmdsub_heredoc_scanner "$scanner"

  # Known bad: the exact shape of the #1000 defect, apostrophe included.
  cat > "$dir/bad-inline.sh" <<'EOF'
DOD=$(cat <<INNER
- Avoid `--yes`: it would bypass firstmate's authority check.
INNER
)
EOF
  # Known bad: the same trap opened across two lines.
  cat > "$dir/bad-multiline.sh" <<'EOF'
DOD=$(
  cat <<INNER
- Avoid `--yes`: it would bypass firstmate's authority check.
INNER
)
EOF
  # Known bad: quoted close-parens must not hide the later heredoc.
  cat > "$dir/bad-single-quoted-close.sh" <<'EOF'
DOD=$(echo ')' >/dev/null; cat <<INNER
firstmate's brief body
INNER
)
EOF
  cat > "$dir/bad-double-quoted-close.sh" <<'EOF'
DOD=$(echo ")" >/dev/null; cat <<INNER
firstmate's brief body
INNER
)
EOF
  # Known bad: command substitution remains active inside double quotes.
  cat > "$dir/bad-double-quoted-cmdsub.sh" <<'EOF'
DOD="$(cat <<INNER
firstmate's brief body
INNER
)"
EOF
  # Known bad: quoting the delimiter does not avoid the bash 3.2 defect.
  cat > "$dir/bad-single-quoted-delimiter.sh" <<'EOF'
DOD=$(cat <<'INNER'
firstmate's brief body
INNER
)
EOF
  cat > "$dir/bad-double-quoted-delimiter.sh" <<'EOF'
DOD=$(cat <<"INNER"
firstmate's brief body
INNER
)
EOF
  # Known good: the fixed form, plus other legitimate heredoc uses.
  cat > "$dir/good-read-block.sh" <<'EOF'
read_block DOD <<INNER
- Avoid `--yes`: it would bypass firstmate's authority check.
INNER
EOF
  cat > "$dir/good-plain-heredoc.sh" <<'EOF'
cat > "$BRIEF" <<INNER
firstmate's brief body
INNER
EOF
  cat > "$dir/good-group-redirect.sh" <<'EOF'
{ DOD=$(cat); } <<INNER
firstmate's brief body
INNER
EOF
  # Known good: a heredoc body that merely *mentions* the bad construct.
  cat > "$dir/good-body-mentions.sh" <<'EOF'
cat > "$DOC" <<INNER
Never write DOD=$(cat <<EOF ... EOF) - it breaks bash 3.2.
INNER
EOF
  # Known good: heredoc-looking text inside quotes is only literal text.
  cat > "$dir/good-quoted-operator.sh" <<'EOF'
VALUE=$(printf '%s%s\n' 'single <<INNER text' "double <<INNER text")
EOF

  for f in bad-inline bad-multiline bad-single-quoted-close bad-double-quoted-close bad-double-quoted-cmdsub bad-single-quoted-delimiter bad-double-quoted-delimiter; do
    if out=$(awk -f "$scanner" "$dir/$f.sh" 2>&1); then
      fail "scanner failed to flag known-bad fixture $f.sh (it would not catch issue #1000)"
    fi
    [ -n "$out" ] || fail "scanner flagged $f.sh without reporting the offending line"
  done
  for f in good-read-block good-plain-heredoc good-group-redirect good-body-mentions good-quoted-operator; do
    out=$(awk -f "$scanner" "$dir/$f.sh" 2>&1) \
      || fail "scanner raised a false positive on $f.sh: $out"
  done
  pass "fm-brief.sh: plain-form heredoc-in-\$() scanner is calibrated within its stated scope"
}

# These inherited evidence fixtures pin the partial scanner's known boundary.
# A future scanner improvement should move newly covered cases into the
# calibration set and update the coverage comments above.
test_plain_scanner_known_uncovered_constructs() {
  local dir scanner f out legacy
  dir="$TMP_ROOT/scanner-calibration"
  scanner="$dir/scan.awk"
  [ -f "$scanner" ] || { mkdir -p "$dir"; write_plain_cmdsub_heredoc_scanner "$scanner"; }

  cat > "$dir/boundary-grouping.sh" <<'EOF'
DOD=$( ( true ); cat <<INNER
firstmate's brief body
INNER
)
EOF
  cat > "$dir/boundary-arithmetic.sh" <<'EOF'
DOD=$(echo $((1 + 1)); cat <<INNER
firstmate's brief body
INNER
)
EOF
  cat > "$dir/boundary-subshell.sh" <<'EOF'
DOD=$( (:; :); cat <<INNER
firstmate's brief body
INNER
)
EOF
  cat > "$dir/boundary-case-pattern.sh" <<'EOF'
DOD=$(case x in x) :;; esac; cat <<INNER
firstmate's brief body
INNER
)
EOF
  cat > "$dir/boundary-escaped-paren.sh" <<'EOF'
DOD=$(echo \) >/dev/null; cat <<INNER
firstmate's brief body
INNER
)
EOF

  for f in grouping arithmetic subshell case-pattern; do
    out=$(awk -f "$scanner" "$dir/boundary-$f.sh" 2>&1) \
      || fail "partial scanner now catches boundary-$f.sh; move it into covered calibration and update the coverage comments: $out"
    [ -z "$out" ] || fail "partial scanner emitted unexpected output for uncovered boundary-$f.sh: $out"
  done
  if out=$(awk -f "$scanner" "$dir/boundary-escaped-paren.sh" 2>&1); then
    fail "partial scanner failed to catch the covered escaped-parenthesis boundary fixture"
  fi
  [ -n "$out" ] || fail "partial scanner caught the escaped-parenthesis fixture without reporting the offending line"

  if legacy=$(find_legacy_bash); then
    for f in grouping arithmetic subshell case-pattern escaped-paren; do
      "$legacy" -n "$dir/boundary-$f.sh" 2>/dev/null \
        && fail "legacy bash ($legacy) unexpectedly parsed boundary-$f.sh"
    done
    pass "fm-brief.sh: partial scanner boundary matches inherited bash 3.2 evidence"
  else
    pass "fm-brief.sh: partial scanner boundary pinned; no bash 3.x here to reconfirm inherited evidence"
  fi
}

# This portable partial backstop catches common plain reintroductions on any
# bash. Unnesting the heredocs is the actual fix, and CI's macos-stock-bash
# job is authoritative for grouping, arithmetic, subshell, and case-pattern
# forms that require real shell parsing.
test_no_plainly_nested_heredoc_in_command_substitution() {
  local scanner out
  scanner="$TMP_ROOT/scanner-calibration/scan.awk"
  [ -f "$scanner" ] || { mkdir -p "$TMP_ROOT/scanner-calibration"; write_plain_cmdsub_heredoc_scanner "$scanner"; }
  if ! out=$(awk -f "$scanner" "$ROOT/bin/fm-brief.sh" 2>&1); then
    fail "bin/fm-brief.sh contains a plain heredoc nested inside \$(...), a form bash 3.2 can misparse.
This partial scanner covers direct VAR=\$(cat <<EOF forms, quoted delimiters, multi-line '\$(' openers, and quoted-parenthesis evasion.
It does not parse grouping, arithmetic, subshell, or case-pattern parentheses.
CI's macos-stock-bash job is the authoritative bash 3.2 check for the full class.
Use 'read_block VAR <<EOF' so the heredoc attaches to the call site instead.
Offending lines:
$out"
  fi
  pass "fm-brief.sh: no plainly nested heredoc is inside a command substitution"
}

# A real bash 3.x must actually choke on a covered plain fixture. Without this,
# the partial scanner could drift away from the defect it is meant to backstop.
test_legacy_bash_rejects_plain_nested_heredoc() {
  local legacy dir
  if ! legacy=$(find_legacy_bash); then
    pass "fm-brief.sh: no bash 3.x here to reconfirm the covered plain form"
    return 0
  fi
  dir="$TMP_ROOT/scanner-calibration"
  [ -f "$dir/bad-inline.sh" ] || fail "calibration fixtures missing; run the scanner calibration test first"
  "$legacy" -n "$dir/bad-inline.sh" 2>/dev/null \
    && fail "legacy bash ($legacy) parsed the covered plain fixture; the partial scanner may no longer describe a real defect"
  "$legacy" -n "$dir/good-read-block.sh" 2>/dev/null \
    || fail "legacy bash ($legacy) rejected the replacement form 'read_block VAR <<EOF'"
  pass "fm-brief.sh: legacy bash rejects the covered plain form and accepts the replacement"
}

# read_block replaces `VAR=$(cat <<EOF ...)`, so it must reproduce that
# assignment byte for byte - including stripped trailing newlines - or every
# generated brief silently changes shape. The real helper is extracted from
# the script rather than retyped, so this cannot drift from the source.
test_read_block_matches_command_substitution_semantics() {
  local probe out
  probe="$TMP_ROOT/read-block-probe.sh"
  {
    printf 'set -eu\n'
    awk '/^read_block\(\) \{/, /^\}/' "$ROOT/bin/fm-brief.sh"
    cat <<'PROBE'
WORD=world
read_block VIA_HELPER <<EOF
hello $WORD
a "quoted" line and a (paren)
trailing text
EOF
VIA_CMDSUB=$(cat <<EOF
hello $WORD
a "quoted" line and a (paren)
trailing text
EOF
)
[ "$VIA_HELPER" = "$VIA_CMDSUB" ] || { printf 'MISMATCH\n[%s]\n[%s]\n' "$VIA_HELPER" "$VIA_CMDSUB"; exit 1; }
printf 'MATCH\n'
PROBE
  } > "$probe"
  out=$(bash "$probe" 2>&1) \
    || fail "read_block does not match \$(cat <<EOF) semantics: $out"
  [ "$out" = "MATCH" ] || fail "read_block semantics probe reported: $out"
  pass "fm-brief.sh: read_block reproduces \$(cat <<EOF) assignment semantics"
}

test_help_includes_entire_header() {
  local help
  help=$("$ROOT/bin/fm-brief.sh" --help)
  assert_contains "$help" "Refuses to overwrite an existing brief." "fm-brief.sh --help omitted its header terminator"
  pass "fm-brief.sh: --help renders the complete header"
}

# Registry with one project per delivery mode, so each ship-mode DOD branch is
# exercised. A project absent from the registry defaults to no-mistakes.
write_registry() {
  local home=$1
  mkdir -p "$home/data"
  cat > "$home/data/projects.md" <<'EOF'
- direct-proj [direct-PR] - fixture for direct-PR mode (added 2026-07-01)
- local-proj [local-only] - fixture for local-only mode (added 2026-07-01)
EOF
}

# fm-brief.sh must exit 0 and produce a brief with no unreplaced shell
# metacharacter corruption for every ship delivery mode. This also guards
# against any *new* unescaped apostrophe or unbalanced quote later added to
# one of these DOD blocks, since a broken heredoc corrupts or empties the
# generated brief content, not just the script's own syntax.
test_ship_modes_generate_clean_briefs() {
  local home id brief status
  home="$TMP_ROOT/ship-home"
  write_registry "$home"

  for id_proj in "brief-nomistakes-a1:no-registry-proj" "brief-directpr-a2:direct-proj" "brief-localonly-a3:local-proj"; do
    id=${id_proj%%:*}
    proj=${id_proj##*:}
    FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" "$proj" >/dev/null 2>&1; status=$?
    expect_code 0 "$status" "fm-brief.sh $id $proj should exit 0"
    brief="$home/data/$id/brief.md"
    assert_present "$brief" "$id: brief was not scaffolded"
    assert_grep "# Definition of done" "$brief" "$id: brief missing Definition of done section"
    assert_grep "{TASK}" "$brief" "$id: brief missing the {TASK} placeholder"
    assert_grep "mid-task \`working:\` line (including setup complete) is nonterminal" "$brief" \
      "$id: brief missing nonterminal working:/setup-complete gate protection"
    assert_no_grep "EOF" "$brief" "$id: brief leaked a heredoc EOF marker (unterminated heredoc)"
  done
  pass "fm-brief.sh: no-mistakes/direct-PR/local-only briefs generate cleanly"
}

test_faster_paths_use_configured_authority_without_stacked_review() {
  local home id brief
  home="$TMP_ROOT/configured-authority-home"
  write_registry "$home"
  id="brief-direct-authority-a4"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" direct-proj >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_grep "The configured merge authority decides whether to merge the PR; firstmate relays the outcome." "$brief" \
    "direct-PR brief lost configured merge authority"
  assert_no_grep "The captain reviews and merges the PR" "$brief" \
    "direct-PR brief hard-coded captain-only authority"
  id="brief-local-authority-a4"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" local-proj >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_grep "The configured merge authority approves the ready branch, then firstmate merges it into local \`main\` through the guarded fast-forward path." "$brief" \
    "local-only brief lost configured merge authority and guarded landing"
  assert_no_grep "The captain approves the ready branch" "$brief" \
    "local-only brief hard-coded captain-only authority"
  assert_no_grep "Firstmate then reviews your branch diff" "$brief" \
    "local-only brief retained a personal review stacked on the selected delivery path"
  pass "fm-brief.sh: faster paths use configured authority without stacked review"
}

# Pin the specific line the bug lived on: the no-mistakes DOD's no-mistakes
# reference must render as plain prose with no dangling apostrophe artifact.
test_no_mistakes_dod_wording() {
  local home id brief
  home="$TMP_ROOT/wording-home"
  mkdir -p "$home/data"
  id="brief-wording-b1"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" some-proj >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_present "$brief" "brief was not scaffolded"
  assert_grep "no-mistakes itself provides for the mechanics" "$brief" \
    "no-mistakes DOD lost its guidance-reference sentence"
  # shellcheck disable=SC2016  # single quotes are deliberate: the backticks must stay literal
  assert_grep '`no-mistakes axi run --help`' "$brief" \
    "no-mistakes DOD must render literal backticks around the help command"
  # shellcheck disable=SC2016  # single quotes are deliberate: the backticks must stay literal
  assert_grep '`help`' "$brief" \
    "no-mistakes DOD must render literal backticks around help"
  assert_no_grep "no-mistakes' own guidance" "$brief" \
    "no-mistakes DOD regressed to the apostrophe form that breaks bash -n"
  # The live canary for issue #1000. This possessive is what broke the ship
  # path under bash 3.2, and it is deliberately KEPT: the construct fix, not
  # the removal of an apostrophe, is what makes the script parse. If some
  # future change re-nests these heredocs inside $(...), this sentence stops
  # rendering and the guards above go red.
  assert_grep "bypass firstmate's authority check" "$brief" \
    "no-mistakes DOD lost the possessive that proves apostrophes are safe in these bodies"
  pass "fm-brief.sh: no-mistakes DOD wording avoids the apostrophe regression"
}

test_ship_project_memory_wording() {
  local home id brief
  home="$TMP_ROOT/project-memory-home"
  mkdir -p "$home/data"
  id="brief-memory-c1"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" some-proj >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_present "$brief" "brief was not scaffolded"
  assert_grep "Record only project knowledge useful to almost every future session." "$brief" \
    "project-memory contract lost the durable-knowledge bar"
  assert_grep "prefer a pointer to the authoritative file, command, or doc over copying the detail" "$brief" \
    "project-memory contract lost pointer-over-copy guidance"
  assert_grep "lacks \`## Maintaining this file\`, add that short self-governance section" "$brief" \
    "project-memory contract lost the self-governance add-in-same-pass rule"
  pass "fm-brief.sh: ship project-memory wording carries the AGENTS.md authoring bar"
}

test_herdr_lab_contract_is_explicit_and_complete() {
  local home id brief
  home="$TMP_ROOT/herdr-lab-home"
  mkdir -p "$home/data"
  id="brief-herdr-lab-d1"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" firstmate --herdr-lab >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_present "$brief" "Herdr lab brief was not scaffolded"
  assert_grep "# Herdr isolation - HARD SAFETY CONTRACT" "$brief" \
    "Herdr lab brief missing its hard safety contract"
  assert_grep "HERDR_LAB_HELPER='$ROOT/bin/fm-herdr-lab.sh'" "$brief" \
    "Herdr lab brief must bind the absolute Firstmate helper path"
  assert_grep "HERDR_LAB_SESSION=\$(\"\$HERDR_LAB_HELPER\" name $id)" "$brief" \
    "Herdr lab brief missing helper-owned session naming"
  assert_grep "\"\$HERDR_LAB_HELPER\" provision \"\$HERDR_LAB_SESSION\"" "$brief" \
    "Herdr lab brief missing helper-owned provisioning"
  assert_grep "\"\$HERDR_LAB_HELPER\" teardown \"\$HERDR_LAB_SESSION\"" "$brief" \
    "Herdr lab brief missing helper-owned teardown"
  assert_grep "required trailing \`--session \"\$HERDR_LAB_SESSION\"\`" "$brief" \
    "Herdr lab brief missing the per-call trailing session contract"
  assert_grep "direct \`herdr server stop\`" "$brief" \
    "Herdr lab brief missing the forbidden server-global command list"
  assert_grep "records the live default session before provisioning" "$brief" \
    "Herdr lab brief missing the before tripwire"
  assert_grep "verifies the identical fleet state after teardown" "$brief" \
    "Herdr lab brief missing the after tripwire"
  assert_no_grep "Herdr lifecycle declaration - NOT ENABLED" "$brief" \
    "Herdr lab brief retained the unguarded declaration"
  pass "fm-brief.sh: --herdr-lab emits the complete hard safety contract"
}

test_herdr_lab_contract_quotes_foreign_firstmate_path() {
  local home id brief foreign_root helper
  home="$TMP_ROOT/herdr-lab-foreign-home"
  foreign_root="$TMP_ROOT/firstmate helper's root"
  mkdir -p "$home/data"
  id="brief-herdr-lab-foreign-d2"
  helper=$(printf '%s' "$foreign_root/bin/fm-herdr-lab.sh" | sed "s/'/'\\\\''/g")
  helper="'$helper'"
  FM_HOME="$home" FM_ROOT_OVERRIDE="$foreign_root" "$ROOT/bin/fm-brief.sh" "$id" foreign --scout --herdr-lab >/dev/null 2>&1
  brief="$home/data/$id/brief.md"
  assert_grep "HERDR_LAB_HELPER=$helper" "$brief" \
    "Herdr lab brief must shell-quote an absolute Firstmate helper path"
  assert_no_grep "bin/fm-herdr-lab.sh name $id" "$brief" \
    "Herdr lab brief must not invoke a worktree-relative helper"
  pass "fm-brief.sh: --herdr-lab uses its quoted Firstmate-owned helper path"
}

test_herdr_lab_omission_is_loud_for_ship_and_scout() {
  local home id brief
  home="$TMP_ROOT/herdr-gate-home"
  mkdir -p "$home/data"
  for kind in ship scout; do
    id="brief-herdr-gate-$kind"
    if [ "$kind" = scout ]; then
      FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" firstmate --scout >/dev/null 2>&1
    else
      FM_HOME="$home" "$ROOT/bin/fm-brief.sh" "$id" firstmate >/dev/null 2>&1
    fi
    brief="$home/data/$id/brief.md"
    assert_grep "# Herdr lifecycle declaration - NOT ENABLED" "$brief" \
      "$kind brief silently omitted the Herdr declaration"
    assert_grep "regenerate the brief with \`--herdr-lab\` before dispatch" "$brief" \
      "$kind brief missing the fail-visible regeneration instruction"
  done
  pass "fm-brief.sh: ship and scout scaffolds make omitted Herdr intent fail-visible"
}

test_secondmate_no_projects_charter() {
  local home brief status
  home="$TMP_ROOT/no-projects-home"
  mkdir -p "$home/data"

  # The deliberate --no-projects signal scaffolds a valid project-less charter for
  # a domain whose subject is the firstmate repo itself (no clones needed).
  FM_HOME="$home" FM_SECONDMATE_CHARTER='firstmate self-development' \
    FM_SECONDMATE_SCOPE='firstmate repo work' \
    "$ROOT/bin/fm-brief.sh" fdev --secondmate --no-projects >/dev/null 2>&1; status=$?
  expect_code 0 "$status" "--no-projects secondmate brief should exit 0"
  brief="$home/data/fdev/brief.md"
  assert_present "$brief" "project-less charter was not scaffolded"
  assert_grep "# Project clones" "$brief" "project-less charter dropped the Project clones heading"
  assert_grep "None. This is a project-less domain" "$brief" \
    "project-less charter did not render a sensible no-clones note"
  assert_grep "its crews take pooled worktrees of that repo" "$brief" \
    "project-less charter operating model lost the pooled-worktree note"
  assert_no_grep "The projects above are local clones" "$brief" \
    "project-less charter kept the with-projects operating-model line"
  assert_grep 'working [key=<work-slug>]' "$brief" \
    "secondmate charter did not key material routed-work phases"
  assert_grep 'resolved [key=<work-slug>]' "$brief" \
    "secondmate charter did not close a quietly ended routed-work phase"
  assert_grep 'use the same key on its later' "$brief" \
    "secondmate charter did not supersede working phases with later states"
  if grep -nE '^-[[:space:]]*$' "$brief" >/dev/null; then
    fail "project-less charter left a stray empty project bullet"
  fi

  # Accidental omission (no projects, no signal) still fails loudly, writing nothing.
  FM_HOME="$home" FM_SECONDMATE_CHARTER='x' "$ROOT/bin/fm-brief.sh" oops --secondmate >/dev/null 2>&1; status=$?
  expect_code 1 "$status" "secondmate brief with no projects and no --no-projects must fail"
  assert_absent "$home/data/oops/brief.md" "loud-failure secondmate brief still wrote a file"

  # --no-projects is mutually exclusive with a project list.
  FM_HOME="$home" FM_SECONDMATE_CHARTER='x' "$ROOT/bin/fm-brief.sh" oops2 --secondmate --no-projects alpha >/dev/null 2>&1; status=$?
  expect_code 1 "$status" "--no-projects combined with a project list must fail"

  # --no-projects applies only to secondmate charters, never a ship/scout brief.
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" oops3 somerepo --no-projects >/dev/null 2>&1; status=$?
  expect_code 1 "$status" "--no-projects on a ship brief must fail"

  pass "fm-brief.sh: --no-projects scaffolds a project-less charter and guards misuse"
}

test_secondmate_marked_request_reporting_contract() {
  local home brief
  home="$TMP_ROOT/marked-request-reporting-home"
  mkdir -p "$home/data"
  FM_HOME="$home" FM_CLASSIFY_PAUSED_VERB=paused \
    FM_SECONDMATE_CHARTER='Handle routed domain work.' \
    "$ROOT/bin/fm-brief.sh" marked-request-reporting --secondmate --no-projects >/dev/null 2>&1
  brief="$home/data/marked-request-reporting/brief.md"

  assert_grep 'A marked request requires one correlated answer after the work' "$brief" \
    "secondmate charter did not require the correlated answer after the work"
  assert_grep 'does not require a separate receipt or start acknowledgement' "$brief" \
    "secondmate charter did not reject a separate receipt/start acknowledgement"
  assert_grep "Never append \`working:\` merely to acknowledge receipt or announce that a marked request has started." "$brief" \
    "secondmate charter did not forbid a generic working acknowledgement"
  assert_no_grep "Give every routed-work phase a stable key: open it with \`working" "$brief" \
    "secondmate charter retained the unconditional working opener"
  assert_grep 'When a routed-work phase has a supervisor-actionable material change worth reporting under the rule above' "$brief" \
    "secondmate charter did not limit keyed phases to reportable material changes"
  assert_grep "If its first reportable event is \`working [key=<work-slug>]: {material phase}\`" "$brief" \
    "secondmate charter lost keyed working syntax for a reportable material phase"
  assert_grep "use the same key on its later \`paused\`, \`done\`, \`failed\`, \`needs-decision\`, or \`blocked\` event" "$brief" \
    "secondmate charter lost same-key closure for a reportable material phase"
  assert_grep 'resolved [key=<work-slug>]' "$brief" \
    "secondmate charter lost resolved closure for a keyed material phase"

  assert_grep 'include that exact token in your parent status reply' "$brief" \
    "secondmate charter lost correlated parent results"
  assert_grep 'For a terse result, a status line is the whole answer.' "$brief" \
    "secondmate charter lost terse result reporting"
  assert_grep 'append a status line that points to that doc' "$brief" \
    "secondmate charter lost detailed document pointers"
  assert_grep 'Report only true captain-relevant outcomes or a declared external wait' "$brief" \
    "secondmate charter lost declared external waits"
  assert_grep 'a captain decision, a real blocker, a failure, or work ready for review' "$brief" \
    "secondmate charter lost decisions, blockers, failures, or ready outcomes"
  assert_grep 'States: working, needs-decision, blocked, paused, done, failed.' "$brief" \
    "secondmate charter changed the preserved status vocabulary"
  pass "fm-brief.sh: marked requests avoid generic acknowledgements and preserve material reporting"
}

test_herdr_lab_contract_applies_to_scouts_but_not_secondmates() {
  local home brief status=0
  home="$TMP_ROOT/herdr-kind-home"
  mkdir -p "$home/data"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" herdr-scout firstmate --scout --herdr-lab >/dev/null 2>&1
  brief="$home/data/herdr-scout/brief.md"
  assert_grep "# Herdr isolation - HARD SAFETY CONTRACT" "$brief" \
    "scout --herdr-lab brief missing the contract"

  FM_HOME="$home" FM_SECONDMATE_CHARTER=ops "$ROOT/bin/fm-brief.sh" herdr-secondmate --secondmate firstmate --herdr-lab >/dev/null 2>&1 || status=$?
  expect_code 1 "$status" "secondmate --herdr-lab must be rejected"
  assert_absent "$home/data/herdr-secondmate/brief.md" \
    "rejected secondmate --herdr-lab still wrote a brief"
  pass "fm-brief.sh: Herdr lab contract covers scouts and rejects secondmate misuse"
}

test_pause_verb_override_renders_all_brief_scaffolds() {
  local home kind id brief
  home="$TMP_ROOT/pause-verb-home"
  mkdir -p "$home/data"

  for kind in ship scout secondmate; do
    id="brief-pause-verb-$kind"
    case "$kind" in
      ship)
        FM_HOME="$home" FM_CLASSIFY_PAUSED_VERB=awaiting \
          "$ROOT/bin/fm-brief.sh" "$id" firstmate >/dev/null 2>&1
        ;;
      scout)
        FM_HOME="$home" FM_CLASSIFY_PAUSED_VERB=awaiting \
          "$ROOT/bin/fm-brief.sh" "$id" firstmate --scout >/dev/null 2>&1
        ;;
      secondmate)
        FM_HOME="$home" FM_CLASSIFY_PAUSED_VERB=awaiting \
          "$ROOT/bin/fm-brief.sh" "$id" --secondmate --no-projects >/dev/null 2>&1
        ;;
    esac
    brief="$home/data/$id/brief.md"
    assert_grep "States: working, needs-decision, blocked, awaiting, done, failed." "$brief" \
      "$kind brief did not render the configured pause verb in its states list"
    # shellcheck disable=SC2016 # Literal backticks and braces must remain unexpanded.
    assert_grep 'Use `awaiting: {why}`' "$brief" \
      "$kind brief did not instruct the configured pause status"
    # shellcheck disable=SC2016 # Literal backticks and braces must remain unexpanded.
    assert_no_grep '`paused: {why}`' "$brief" \
      "$kind brief still instructs the default paused status"
    assert_grep 'or a blocker clears' "$brief" \
      "$kind brief did not require durable resolution when a blocker clears"
  done
  pass "fm-brief.sh: custom pause verb renders in every scaffold"
}

test_scout_and_secondmate_load_decision_hold_policy() {
  local home scout charter
  home="$TMP_ROOT/decision-policy-home"
  mkdir -p "$home/data"
  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" \
    "$ROOT/bin/fm-brief.sh" sample-investigation sample --scout >/dev/null 2>&1
  scout="$home/data/sample-investigation/brief.md"
  assert_grep "$ROOT/.agents/skills/decision-hold-lifecycle/SKILL.md" "$scout" \
    "scout brief did not load the unresolved-decision policy before done"
  assert_grep "pass its shared completion gate for the report and any visual review" "$scout" \
    "scout brief did not cross-reference visual-review completion"
  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_SECONDMATE_CHARTER='sample reviews' \
    "$ROOT/bin/fm-brief.sh" sample-mate --secondmate --no-projects >/dev/null 2>&1
  charter="$home/data/sample-mate/brief.md"
  assert_grep "load \`decision-hold-lifecycle\`" "$charter" \
    "secondmate charter did not load the shared decision policy for detailed investigations"
  pass "fm-brief.sh: investigation and visual-review completions load the shared decision policy"
}

# Scout and secondmate paths still scaffold well-formed briefs.
test_scout_and_secondmate_scaffold() {
  local brief
  FM_HOME="$BRIEF_HOME" "$ROOT/bin/fm-brief.sh" brief-scout-q6 alpha --scout >/dev/null 2>&1 \
    || fail "fm-brief.sh scout scaffold exited non-zero"
  brief="$BRIEF_HOME/data/brief-scout-q6/brief.md"
  assert_present "$brief" "scout brief was not scaffolded"
  assert_grep "SCOUT task" "$brief" "scout brief must declare itself a scout task"
  assert_grep "report.md" "$brief" "scout brief must point at the report deliverable"

  FM_SECONDMATE_CHARTER='Supervise the alpha domain.' \
    FM_HOME="$BRIEF_HOME" "$ROOT/bin/fm-brief.sh" brief-sm-q6 --secondmate alpha >/dev/null 2>&1 \
    || fail "fm-brief.sh secondmate scaffold exited non-zero"
  brief="$BRIEF_HOME/data/brief-sm-q6/brief.md"
  assert_present "$brief" "secondmate charter was not scaffolded"
  assert_grep "persistent second mate" "$brief" \
    "secondmate charter must declare its role"
  pass "fm-brief: scout and secondmate code paths still scaffold well-formed briefs"
}

test_script_parses
test_parses_under_legacy_bash
test_plain_cmdsub_heredoc_scanner_is_calibrated
test_plain_scanner_known_uncovered_constructs
test_no_plainly_nested_heredoc_in_command_substitution
test_legacy_bash_rejects_plain_nested_heredoc
test_read_block_matches_command_substitution_semantics
test_help_includes_entire_header
test_ship_modes_generate_clean_briefs
test_faster_paths_use_configured_authority_without_stacked_review
test_no_mistakes_dod_wording
test_ship_project_memory_wording
test_herdr_lab_contract_is_explicit_and_complete
test_herdr_lab_contract_quotes_foreign_firstmate_path
test_herdr_lab_omission_is_loud_for_ship_and_scout
test_herdr_lab_contract_applies_to_scouts_but_not_secondmates
test_secondmate_no_projects_charter
test_secondmate_marked_request_reporting_contract
test_pause_verb_override_renders_all_brief_scaffolds
test_scout_and_secondmate_load_decision_hold_policy
test_scout_and_secondmate_scaffold
