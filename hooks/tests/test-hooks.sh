#!/usr/bin/env bash
# test-hooks.sh - TDD test suite for hooks/pre-run.sh, hooks/pre-commit.sh, hooks/pre-push.sh
# Tests are written before scripts exist (red phase). Run with: bash hooks/tests/test-hooks.sh

set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PRE_COMMIT="$HOOKS_DIR/pre-commit.sh"
PRE_PUSH="$HOOKS_DIR/pre-push.sh"
PRE_RUN="$HOOKS_DIR/pre-run.sh"
CLAUDE_SETTINGS_FRAGMENT="$HOOKS_DIR/../claude/hooks/settings-fragment.json"

PASS=0
FAIL=0
ERRORS_FILE=$(mktemp)

pass() {
  echo "PASS: $1"
  PASS=$((PASS + 1))
}

fail() {
  echo "FAIL: $1"
  echo "      $2"
  FAIL=$((FAIL + 1))
}

# Run a hook script, capturing stdout and exit code.
# Uses `set -uo pipefail` (no -e) so non-zero exit codes from scripts are captured
# cleanly rather than aborting the test runner.
# Sets globals: OUTPUT, ERRORS (stderr), EXIT_CODE
# Optional extra args after input are passed as env vars via `env` (e.g. HOOK_BRANCH_OVERRIDE=main)
run_hook() {
  local script="$1"
  local input="$2"
  shift 2
  EXIT_CODE=0
  OUTPUT=$(echo "$input" | env "$@" bash "$script" 2>"$ERRORS_FILE") || EXIT_CODE=$?
  ERRORS=$(cat "$ERRORS_FILE")
}

# ---------------------------------------------------------------------------
# pre-commit tests
# ---------------------------------------------------------------------------

# Test 1: Commit subject >50 chars -> exit 2
INPUT=$(jq -n --arg cmd "git commit -m 'Add a very long commit message that definitely exceeds the fifty character limit'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 2 ]; then
  pass "pre-commit: subject >50 chars -> exit 2"
else
  fail "pre-commit: subject >50 chars -> exit 2" "got exit $EXIT_CODE"
fi

# Test 2: Past-tense first word ("Added feature") -> exit 2
# "Added" is not in the allowlist; suffix check fires because it ends in -ed.
INPUT=$(jq -n --arg cmd "git commit -m 'Added feature'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 2 ]; then
  pass "pre-commit: past-tense (-ed) first word -> exit 2"
else
  fail "pre-commit: past-tense (-ed) first word -> exit 2" "got exit $EXIT_CODE"
fi

# Test 3: Gerund first word ("Adding feature") -> exit 2
# "Adding" is not in the allowlist; suffix check fires because it ends in -ing.
INPUT=$(jq -n --arg cmd "git commit -m 'Adding feature'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 2 ]; then
  pass "pre-commit: gerund (-ing) first word -> exit 2"
else
  fail "pre-commit: gerund (-ing) first word -> exit 2" "got exit $EXIT_CODE"
fi

# Test 4: Imperative first word ("Add feature") -> exit 0
# "Add" is in the allowlist; allowlist check fires before suffix check.
INPUT=$(jq -n --arg cmd "git commit -m 'Add feature'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: imperative first word -> exit 0"
else
  fail "pre-commit: imperative first word -> exit 0" "got exit $EXIT_CODE"
fi

# Test 5: Non-git command -> exit 0 (pass through)
INPUT=$(jq -n --arg cmd "echo hello" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT"
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: non-git command -> exit 0 (pass through)"
else
  fail "pre-commit: non-git command -> exit 0 (pass through)" "got exit $EXIT_CODE"
fi

# Test 6: Missing -m flag -> exit 0 (conservative)
INPUT=$(jq -n --arg cmd "git commit --allow-empty" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: missing -m flag -> exit 0 (conservative)"
else
  fail "pre-commit: missing -m flag -> exit 0 (conservative)" "got exit $EXIT_CODE"
fi

# Test 7: "Fix" as first word -> exit 0 (explicit allowlist entry)
# "Fix" is in the allowlist; the -ed/-ing suffix check is skipped entirely.
INPUT=$(jq -n --arg cmd "git commit -m 'Fix login redirect bug'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: 'Fix' first word (allowlist) -> exit 0"
else
  fail "pre-commit: 'Fix' first word (allowlist) -> exit 0" "got exit $EXIT_CODE"
fi

# Test 8: "Address" as first word -> exit 0 (explicit allowlist entry)
# "Address" ends in -ess; the allowlist protects it from any overly-broad suffix
# matching. Tests that the allowlist check runs before the suffix check.
INPUT=$(jq -n --arg cmd "git commit -m 'Address review feedback'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: 'Address' first word (allowlist) -> exit 0"
else
  fail "pre-commit: 'Address' first word (allowlist) -> exit 0" "got exit $EXIT_CODE"
fi

# Test 9: "Process" as first word -> exit 0 (explicit allowlist entry)
# "Process" ends in -ess; same allowlist-before-suffix-check rationale as "Address".
INPUT=$(jq -n --arg cmd "git commit -m 'Process payment webhook events'" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: 'Process' first word (allowlist) -> exit 0"
else
  fail "pre-commit: 'Process' first word (allowlist) -> exit 0" "got exit $EXIT_CODE"
fi

# Test 10: Double-quoted -m value is parsed correctly -> exit 0
# Verifies the parser strips both single and double quote styles.
INPUT=$(jq -n --arg cmd 'git commit -m "Add double-quoted subject"' \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: double-quoted -m value parsed correctly -> exit 0"
else
  fail "pre-commit: double-quoted -m value parsed correctly -> exit 0" "got exit $EXIT_CODE"
fi

# Test 11: Double-quoted -m with -ed first word -> exit 2
# Verifies the parser strips double quotes before applying the mood check.
INPUT=$(jq -n --arg cmd 'git commit -m "Added double-quoted subject"' \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 2 ]; then
  pass "pre-commit: double-quoted -m with -ed first word -> exit 2"
else
  fail "pre-commit: double-quoted -m with -ed first word -> exit 2" "got exit $EXIT_CODE"
fi

# ---------------------------------------------------------------------------
# pre-push tests
# ---------------------------------------------------------------------------

PP_TMPDIR_BASE=$(mktemp -d)

_pp_make_python_project() {
  local dir="$1"
  local test_body="$2"
  mkdir -p "$dir/tests"
  printf '[project]\nname = "fixture"\nversion = "0.0.1"\n' > "$dir/pyproject.toml"
  printf '%s\n' "$test_body" > "$dir/tests/test_fixture.py"
  # asdf resolves the `python` shim from a local .tool-versions, same as
  # real project dirs (recetario, arguiano) — fixtures need one too.
  if command -v asdf >/dev/null 2>&1; then
    local py_version
    py_version=$(asdf list python 2>/dev/null | tail -n1 | tr -d ' *')
    [ -n "$py_version" ] && printf 'python %s\n' "$py_version" > "$dir/.tool-versions"
  fi
}

# Test 12: git push in a Python project with a passing test suite -> exit 0
PP_PASS_DIR="$PP_TMPDIR_BASE/passing"
_pp_make_python_project "$PP_PASS_DIR" $'def test_ok():\n    assert True'
INPUT=$(jq -n --arg cmd "git push origin main" --arg cwd "$PP_PASS_DIR" \
  '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
run_hook "$PRE_PUSH" "$INPUT"
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-push: passing pytest suite -> exit 0"
else
  fail "pre-push: passing pytest suite -> exit 0" "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Test 13: git push in a Python project with a failing test suite -> exit 2, message shown
PP_FAIL_DIR="$PP_TMPDIR_BASE/failing"
_pp_make_python_project "$PP_FAIL_DIR" $'def test_broken():\n    assert False'
INPUT=$(jq -n --arg cmd "git push origin main" --arg cwd "$PP_FAIL_DIR" \
  '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
run_hook "$PRE_PUSH" "$INPUT"
if [ "$EXIT_CODE" -eq 2 ] && echo "$ERRORS" | grep -q "test_broken"; then
  pass "pre-push: failing pytest suite -> exit 2 with failure output"
else
  fail "pre-push: failing pytest suite -> exit 2 with failure output" \
    "exit=$EXIT_CODE stderr=$(echo "$ERRORS" | head -3)"
fi

# Test 14: git push in a directory with no recognized test runner -> exit 0 (can't enforce)
PP_NONE_DIR="$PP_TMPDIR_BASE/no-project"
mkdir -p "$PP_NONE_DIR"
INPUT=$(jq -n --arg cmd "git push origin main" --arg cwd "$PP_NONE_DIR" \
  '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
run_hook "$PRE_PUSH" "$INPUT"
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-push: no recognized test runner -> exit 0 (pass through)"
else
  fail "pre-push: no recognized test runner -> exit 0 (pass through)" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Test 15: Non-push command -> exit 0 AND stdout is empty
INPUT=$(jq -n --arg cmd "git status" \
  '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_PUSH" "$INPUT"
if [ "$EXIT_CODE" -eq 0 ] && [ -z "$OUTPUT" ]; then
  pass "pre-push: non-push command -> exit 0 and empty stdout"
else
  fail "pre-push: non-push command -> exit 0 and empty stdout" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Every way of writing a push must reach the gate, in the repo it pushes from.
# expect_push <exit code> <description> <command> [cwd]
expect_push() {
  local expected="$1" name="$2" cmd="$3" cwd="${4:-$PP_NONE_DIR}"
  INPUT=$(jq -n --arg cmd "$cmd" --arg cwd "$cwd" '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
  run_hook "$PRE_PUSH" "$INPUT"
  if [ "$EXIT_CODE" -eq "$expected" ]; then
    pass "pre-push: $name -> exit $expected"
  else
    fail "pre-push: $name -> exit $expected" "got exit $EXIT_CODE stderr=$(echo "$ERRORS" | head -3)"
  fi
}

F="$PP_FAIL_DIR"
expect_push 2 "git -C <path> push" "git -C $F push origin main"
expect_push 2 "git -C with a quoted path" "git -C \"$F\" push"
expect_push 2 "git -C with a relative path" "git -C failing push" "$PP_TMPDIR_BASE"
expect_push 2 "git -c option before push" "git -c push.default=current push" "$F"
expect_push 2 "rtk git push" "rtk git push" "$F"
expect_push 2 "env assignment before git" "GIT_SSH_COMMAND='ssh -v' git push" "$F"
expect_push 2 "push after &&" "git status && git push" "$F"
expect_push 2 "push on a later line" $'git status\ngit push' "$F"
expect_push 2 "push after a semicolon" "git status; git push" "$F"
expect_push 2 "cd then push" "cd $F && git push"
expect_push 2 "subshell cd then push" "(cd $F && git push)"
expect_push 0 "cd inside a subshell does not leak" "(cd $F); git push"
expect_push 2 "path in a variable set by the command" "D=$PP_TMPDIR_BASE; git -C \$D/failing push"
expect_push 2 "push with redirect and pipe" "git -C $F push 2>&1 | tail -1"
expect_push 2 "push inside an if" "if true; then git -C $F push; fi"
expect_push 2 "push in a bash heredoc" $'bash <<\'E\'\nset -e\ngit -C '"$F"$' push\nE'
expect_push 2 "push in a piped bash heredoc" $'bash <<E | tail -3\ngit -C '"$F"$' push\nE'
expect_push 2 "push after a heredoc written to a file" $'cat <<E > notes && git -C '"$F"$' push\nit\'s text\nE'
expect_push 2 "push with its output captured" "out=\$(git -C $F push 2>&1); echo \$out"
expect_push 2 "push captured inside double quotes" "echo \"result: \$(cd $F && git push)\""
expect_push 2 "push in bash -c" "bash -c 'git -C $F push'"
expect_push 2 "second repo fails" "git -C $PP_PASS_DIR push && git -C $F push"
expect_push 0 "git -C to a passing repo from a failing one" "git -C $PP_PASS_DIR push" "$F"
expect_push 0 "push only mentioned in quotes" "echo 'run; git push' && git log --grep 'git push'" "$F"
expect_push 0 "push only mentioned in a comment" $'git status # then\n# git push' "$F"
expect_push 0 "push only written to a file" $'cat > notes <<E\ngit push\nE' "$F"
expect_push 0 "push on another host" "ssh box 'git push'" "$F"
expect_push 0 "git stash push" "git stash push -m wip" "$F"
expect_push 2 "path that cannot be worked out" "for r in a b; do git -C $PP_TMPDIR_BASE/\$r push; done"
if echo "$ERRORS" | grep -q 'literal path'; then
  pass "pre-push: unknown path -> says to use a literal path"
else
  fail "pre-push: unknown path -> says to use a literal path" "stderr=$ERRORS"
fi

# A subdirectory pushes the whole repo, so the whole repo's tests must run
PP_GIT_DIR="$PP_TMPDIR_BASE/gitrepo"
_pp_make_python_project "$PP_GIT_DIR" $'def test_broken():\n    assert False'
git -C "$PP_GIT_DIR" init -q
expect_push 2 "push from a subdirectory of the repo" "git -C $PP_GIT_DIR/tests push"

# A repo with its own .venv and no asdf version, where `python` does not run
PP_VENV_DIR="$PP_TMPDIR_BASE/venv-only"
_pp_make_python_project "$PP_VENV_DIR" $'def test_ok():\n    assert True'
rm -f "$PP_VENV_DIR/.tool-versions"
mkdir -p "$PP_VENV_DIR/.venv/bin" "$PP_TMPDIR_BASE/bin"
printf '#!/bin/sh\nexit 126\n' > "$PP_TMPDIR_BASE/bin/python"
printf '#!/bin/sh\nexit 0\n' > "$PP_VENV_DIR/.venv/bin/python"
chmod +x "$PP_TMPDIR_BASE/bin/python" "$PP_VENV_DIR/.venv/bin/python"
INPUT=$(jq -n --arg cmd "git push" --arg cwd "$PP_VENV_DIR" '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
run_hook "$PRE_PUSH" "$INPUT" PATH="$PP_TMPDIR_BASE/bin:$PATH"
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-push: broken python on PATH -> uses the repo's .venv"
else
  fail "pre-push: broken python on PATH -> uses the repo's .venv" "exit=$EXIT_CODE stderr=$ERRORS"
fi

# ---------------------------------------------------------------------------
# pre-commit: every way of writing a commit
# ---------------------------------------------------------------------------

PC_MAIN="$PP_TMPDIR_BASE/on-main"
PC_FEATURE="$PP_TMPDIR_BASE/on-feature"
git init -q -b main "$PC_MAIN"
git init -q -b feature "$PC_FEATURE"

# expect_commit <exit code> <description> <command> [cwd]
expect_commit() {
  local expected="$1" name="$2" cmd="$3" cwd="${4:-$PC_FEATURE}"
  INPUT=$(jq -n --arg cmd "$cmd" --arg cwd "$cwd" '{"tool_input": {"command": $cmd}, "cwd": $cwd}')
  run_hook "$PRE_COMMIT" "$INPUT"
  if [ "$EXIT_CODE" -eq "$expected" ]; then
    pass "pre-commit: $name -> exit $expected"
  else
    fail "pre-commit: $name -> exit $expected" "got exit $EXIT_CODE stderr=$ERRORS"
  fi
}

expect_commit 2 "git -C to a repo on main" "git -C $PC_MAIN commit -m 'Add x'"
expect_commit 0 "git -C to a feature branch from main" "git -C $PC_FEATURE commit -m 'Add x'" "$PC_MAIN"
expect_commit 2 "git -C checks the subject" "git -C $PC_FEATURE commit -m 'Added x'"
expect_commit 2 "rtk git commit after git add" "rtk git add . && rtk git commit -m 'Added x'"
expect_commit 0 "branch created in the same command" "git checkout -q -b fix && git commit -m 'Add x'" "$PC_MAIN"
expect_commit 2 "switching to main in the same command" "git switch main && git commit -m 'Add x'"
expect_commit 0 "subject comes from the commit, not another -m" "git tag -a v1 -m 'Tagged v1' && git commit -m 'Add x'"
expect_commit 0 "later -m paragraphs are not the subject" "git commit -m 'Add x' -m 'Added a very long body line that goes well past fifty characters.'"
expect_commit 2 "-am is checked" "git commit -am 'Added x'"
expect_commit 2 "--message= is checked" "git commit --message='Added x'"
expect_commit 0 "apostrophe inside a double-quoted subject" "git commit -m \"Fix the worker's crash\""
expect_commit 0 "branch name from a variable the hook can't read" "git checkout -b \$(date +%s) && git commit -m 'Add x'" "$PC_MAIN"
expect_commit 0 "message built by a command substitution" $'git commit -m "$(cat <<\'E\'\nAdded a (long) subject that nobody could check, as it is built by cat\nE\n)"'
expect_commit 2 "commit in a loop over repos" "for r in a b; do git -C /x/\$r commit -m 'Add x'; done"
expect_commit 0 "commit on another host" "ssh box \"git commit -m 'Added x'\"" "$PC_MAIN"

rm -rf "$PP_TMPDIR_BASE"

# ---------------------------------------------------------------------------
# pre-run tests
# ---------------------------------------------------------------------------

TMPDIR_BASE=$(mktemp -d)
trap 'rm -rf "$TMPDIR_BASE" "$ERRORS_FILE"' EXIT

# Test 14: cwd contains tasks/lessons.md -> stdout contains "additionalContext"
# Only the immediate $cwd is checked; no parent-directory walk.
LESSONS_DIR="$TMPDIR_BASE/with-lessons"
mkdir -p "$LESSONS_DIR/tasks"
printf '## Lesson 1\n**Rule:** Always write tests first.\n' > "$LESSONS_DIR/tasks/lessons.md"

INPUT=$(jq -n --arg cwd "$LESSONS_DIR" '{"cwd": $cwd}')
run_hook "$PRE_RUN" "$INPUT"
if echo "$OUTPUT" | grep -q "additionalContext"; then
  pass "pre-run: cwd with tasks/lessons.md -> stdout contains 'additionalContext'"
else
  fail "pre-run: cwd with tasks/lessons.md -> stdout contains 'additionalContext'" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Test 15: cwd has no tasks/lessons.md -> stdout is empty AND exit 0
NO_LESSONS_DIR="$TMPDIR_BASE/no-lessons"
mkdir -p "$NO_LESSONS_DIR"

INPUT=$(jq -n --arg cwd "$NO_LESSONS_DIR" '{"cwd": $cwd}')
run_hook "$PRE_RUN" "$INPUT"
if [ "$EXIT_CODE" -eq 0 ] && [ -z "$OUTPUT" ]; then
  pass "pre-run: cwd without tasks/lessons.md -> empty stdout and exit 0"
else
  fail "pre-run: cwd without tasks/lessons.md -> empty stdout and exit 0" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# ---------------------------------------------------------------------------
# pre-commit branch guard + Co-Authored-By advisory tests
# ---------------------------------------------------------------------------

# Test 16: Commit on branch 'main' -> exit 2 (blocked)
INPUT=$(jq -n --arg cmd "git commit -m 'Add feature'" '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=main
if [ "$EXIT_CODE" -eq 2 ]; then
  pass "pre-commit: commit on branch 'main' -> exit 2 (blocked)"
else
  fail "pre-commit: commit on branch 'main' -> exit 2 (blocked)" "got exit $EXIT_CODE"
fi

# Test 17: Commit on branch 'feature/my-feature' -> exit 0 (valid message passes)
INPUT=$(jq -n --arg cmd "git commit -m 'Add feature'" '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/my-feature
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: commit on branch 'feature/my-feature' -> exit 0"
else
  fail "pre-commit: commit on branch 'feature/my-feature' -> exit 0" "got exit $EXIT_CODE"
fi

# Test 18: Valid commit with no Co-Authored-By -> exit 0 AND stdout contains advisory
INPUT=$(jq -n --arg cmd "git commit -m 'Add feature'" '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ] && echo "$OUTPUT" | grep -q "Co-Authored-By"; then
  pass "pre-commit: no Co-Authored-By -> exit 0 and advisory in stdout"
else
  fail "pre-commit: no Co-Authored-By -> exit 0 and advisory in stdout" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Test 19: Valid commit WITH Co-Authored-By -> exit 0 AND stdout does NOT contain advisory
CMD="git commit -m 'Add feature' -m 'Co-Authored-By: claude-sonnet-4-6 <noreply@anthropic.com>'"
INPUT=$(jq -n --arg cmd "$CMD" '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ] && ! echo "$OUTPUT" | grep -q "additionalContext"; then
  pass "pre-commit: Co-Authored-By present -> exit 0 and no advisory in stdout"
else
  fail "pre-commit: Co-Authored-By present -> exit 0 and no advisory in stdout" \
    "exit=$EXIT_CODE output='$OUTPUT'"
fi

# Test 20: Imperative word not in allowlist and no -ed/-ing suffix -> exit 0
# "Tweak" is not in the allowlist but is imperative. Should pass.
INPUT=$(jq -n --arg cmd "git commit -m 'Tweak config timeout'" '{"tool_input": {"command": $cmd}}')
run_hook "$PRE_COMMIT" "$INPUT" HOOK_BRANCH_OVERRIDE=feature/test
if [ "$EXIT_CODE" -eq 0 ]; then
  pass "pre-commit: non-allowlist imperative word ('Tweak') -> exit 0"
else
  fail "pre-commit: non-allowlist imperative word ('Tweak') -> exit 0" "got exit $EXIT_CODE"
fi

# ---------------------------------------------------------------------------
# track-session.sh tests
# ---------------------------------------------------------------------------
TRACK="$HOOKS_DIR/track-session.sh"

SIGNALS_OVERRIDE=""
cleanup_signals() { rm -f "$SIGNALS_OVERRIDE"; }

# Test T1: Skill tool with vps-log-review (has Self-Improvement Protocol) → appends skill name
cleanup_signals
SIGNALS_OVERRIDE=$(mktemp)
INPUT=$(jq -n '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}}')
SIGNALS_OVERRIDE="$SIGNALS_OVERRIDE" run_hook "$TRACK" "$INPUT"
if grep -q "vps-log-review" "$SIGNALS_OVERRIDE" 2>/dev/null; then
  pass "track-session: Skill with SIP section → skill name appended"
else
  fail "track-session: Skill with SIP section → skill name appended" \
       "signals file: $(cat "$SIGNALS_OVERRIDE" 2>/dev/null || echo 'missing')"
fi

# Test T2: Skill tool with brainstorming (no Self-Improvement Protocol) → nothing written
SIGNALS_OVERRIDE=$(mktemp)
cleanup_signals
INPUT=$(jq -n '{"tool_name": "Skill", "tool_input": {"skill": "brainstorming"}}')
SIGNALS_OVERRIDE="$SIGNALS_OVERRIDE" run_hook "$TRACK" "$INPUT"
if [ ! -s "$SIGNALS_OVERRIDE" ]; then
  pass "track-session: Skill without SIP → nothing written"
else
  fail "track-session: Skill without SIP → nothing written" \
       "file unexpectedly contains: $(cat "$SIGNALS_OVERRIDE")"
fi
cleanup_signals

# Test T3: Bash tool with ssh → nothing written (no vps-debug signal; post-session ignored it)
cleanup_signals
SIGNALS_OVERRIDE=$(mktemp)
INPUT=$(jq -n '{"tool_name": "Bash", "tool_input": {"command": "ssh rafaelselles ls"}}')
SIGNALS_OVERRIDE="$SIGNALS_OVERRIDE" run_hook "$TRACK" "$INPUT"
if [ ! -s "$SIGNALS_OVERRIDE" ]; then
  pass "track-session: Bash ssh → nothing written"
else
  fail "track-session: Bash ssh → nothing written" \
       "file unexpectedly contains: $(cat "$SIGNALS_OVERRIDE")"
fi
cleanup_signals

# Test T4: Bash tool without SSH → nothing written
SIGNALS_OVERRIDE=$(mktemp)
cleanup_signals
INPUT=$(jq -n '{"tool_name": "Bash", "tool_input": {"command": "ls -la /tmp"}}')
SIGNALS_OVERRIDE="$SIGNALS_OVERRIDE" run_hook "$TRACK" "$INPUT"
if [ ! -s "$SIGNALS_OVERRIDE" ]; then
  pass "track-session: Bash without SSH → nothing written"
else
  fail "track-session: Bash without SSH → nothing written" \
       "file unexpectedly contains: $(cat "$SIGNALS_OVERRIDE")"
fi
cleanup_signals

# Test T5: distinct transcript paths → signals are isolated per session
SIGNALS_DIR_T=$(mktemp -d)
INPUT=$(jq -n --arg transcript "/tmp/session-a.jsonl" '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}, "transcript_path": $transcript}')
SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_T" run_hook "$TRACK" "$INPUT"
INPUT=$(jq -n --arg transcript "/tmp/session-b.jsonl" '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}, "transcript_path": $transcript}')
SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_T" run_hook "$TRACK" "$INPUT"
SIGNAL_FILE_COUNT=$(find "$SIGNALS_DIR_T" -maxdepth 1 -type f | wc -l | tr -d ' ')
if [ "$SIGNAL_FILE_COUNT" -eq 2 ]; then
  pass "track-session: distinct transcript paths → separate signal files"
else
  fail "track-session: distinct transcript paths → separate signal files" \
       "expected 2 signal files, got $SIGNAL_FILE_COUNT"
fi
rm -rf "$SIGNALS_DIR_T"

# Test T6: Skill agentic-dev-journal (no Self-Improvement Protocol) → still recorded,
# so post-session can tell the review the journal was already written
SIGNALS_OVERRIDE=$(mktemp)
SKILLS_DIR_T=$(mktemp -d)
mkdir -p "$SKILLS_DIR_T/agentic-dev-journal"
printf '# Journal\nNo protocol section here.\n' > "$SKILLS_DIR_T/agentic-dev-journal/SKILL.md"
INPUT=$(jq -n '{"tool_name": "Skill", "tool_input": {"skill": "agentic-dev-journal"}}')
SIGNALS_OVERRIDE="$SIGNALS_OVERRIDE" SKILLS_DIR_OVERRIDE="$SKILLS_DIR_T" run_hook "$TRACK" "$INPUT"
if grep -qx "agentic-dev-journal" "$SIGNALS_OVERRIDE" 2>/dev/null; then
  pass "track-session: Skill agentic-dev-journal → signal written"
else
  fail "track-session: Skill agentic-dev-journal → signal written" \
       "signals file: $(cat "$SIGNALS_OVERRIDE" 2>/dev/null || echo 'missing')"
fi
cleanup_signals
rm -rf "$SKILLS_DIR_T"

# ---------------------------------------------------------------------------
# post-session.sh tests
# ---------------------------------------------------------------------------
POST_SESSION="$HOOKS_DIR/post-session.sh"

# Helper: create a mock claude binary that returns known output
MOCK_CLAUDE_DIR=""
setup_mock_claude() {
  local output="$1"
  local exit_code="${2:-0}"
  MOCK_CLAUDE_DIR=$(mktemp -d)
  printf '#!/usr/bin/env bash\nprintf '"'"'%%b\n'"'"' "%s"\nexit %s\n' "$output" "$exit_code" > "$MOCK_CLAUDE_DIR/claude"
  chmod +x "$MOCK_CLAUDE_DIR/claude"
  export PATH="$MOCK_CLAUDE_DIR:$PATH"
}
cleanup_mock_claude() {
  [ -n "$MOCK_CLAUDE_DIR" ] && rm -rf "$MOCK_CLAUDE_DIR"
  MOCK_CLAUDE_DIR=""
}

# Test P1: stop_hook_active=true → exits 0, produces no output
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
INPUT=$(jq -n '{"stop_hook_active": true, "transcript_path": "/dev/null"}')
OUTPUT=$(echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null)
EXIT_CODE=$?
if [ "$EXIT_CODE" -eq 0 ] && [ -z "$OUTPUT" ]; then
  pass "post-session: stop_hook_active=true → exits 0 silently"
else
  fail "post-session: stop_hook_active=true → exits 0 silently" \
       "exit=$EXIT_CODE output='$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"

# Test P2: non-empty draft → "Review now?" prompt shown
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
setup_mock_claude "## vps-log-review\nAdd new pattern\n## AGENTS.md\nno update needed\n## Journal\nno update needed"
INPUT=$(jq -n '{"stop_hook_active": false, "transcript_path": "/dev/null"}')
OUTPUT=$(printf "N\n" | echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null)
cleanup_mock_claude
if echo "$OUTPUT" | grep -qi "Review now"; then
  pass "post-session: non-empty draft → Review now? prompt shown"
else
  fail "post-session: non-empty draft → Review now? prompt shown" \
       "output='$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"

# Test P3: all sections "no update needed" → exits silently, no prompt
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
setup_mock_claude "## vps-log-review\nno update needed\n## AGENTS.md\nno update needed\n## Journal\nno update needed"
INPUT=$(jq -n '{"stop_hook_active": false, "transcript_path": "/dev/null"}')
OUTPUT=$(echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null)
cleanup_mock_claude
if [ -z "$OUTPUT" ]; then
  pass "post-session: all no update needed → exits silently"
else
  fail "post-session: all no update needed → exits silently" \
       "output='$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"

# Test P4: answer N → pending.md overwritten (not appended)
PENDING_P=$(mktemp)
echo "old content" > "$PENDING_P"
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
setup_mock_claude "## vps-log-review\nAdd new pattern"
INPUT=$(jq -n '{"stop_hook_active": false, "transcript_path": "/dev/null"}')
printf "N\n" | echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null
cleanup_mock_claude
if grep -q "Add new pattern" "$PENDING_P" 2>/dev/null && ! grep -q "old content" "$PENDING_P" 2>/dev/null; then
  pass "post-session: answer N → pending.md overwritten not appended"
else
  fail "post-session: answer N → pending.md overwritten not appended" \
       "pending.md: $(cat "$PENDING_P" 2>/dev/null || echo 'missing')"
fi
rm -f "$PENDING_P" "$SIGNALS_P"

# Test P5: claude -p exits 1 → script exits 0 silently
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
setup_mock_claude "" 1
INPUT=$(jq -n '{"stop_hook_active": false, "transcript_path": "/dev/null"}')
OUTPUT=$(echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null)
EXIT_CODE=$?
cleanup_mock_claude
if [ "$EXIT_CODE" -eq 0 ] && [ -z "$OUTPUT" ]; then
  pass "post-session: claude failure → exits 0 silently"
else
  fail "post-session: claude failure → exits 0 silently" \
       "exit=$EXIT_CODE output='$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"

# Test P6: project CLAUDE.md with Self-Improvement Protocol → included in prompt context
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
PROJECT_DIR_P=$(mktemp -d)
printf '# Project Docs\n## Self-Improvement Protocol\nSave lessons here.\n' > "$PROJECT_DIR_P/CLAUDE.md"
setup_mock_claude "## vps-log-review\nno update needed\n## AGENTS.md\nno update needed\n## Project CLAUDE.md\nAdd gotcha\n## Journal\nno update needed"
INPUT=$(jq -n --arg cwd "$PROJECT_DIR_P" '{"stop_hook_active": false, "transcript_path": "/dev/null", "cwd": $cwd}')
OUTPUT=$(printf "N\n" | echo "$INPUT" | SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null)
cleanup_mock_claude
if echo "$OUTPUT" | grep -q "Review now"; then
  pass "post-session: project CLAUDE.md with Self-Improvement Protocol → prompt shown"
else
  fail "post-session: project CLAUDE.md with Self-Improvement Protocol → prompt shown" \
       "output='$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"
rm -rf "$PROJECT_DIR_P"

# Test P7: project CLAUDE.md without Self-Improvement Protocol → content not included in prompt
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
PROJECT_DIR_P=$(mktemp -d)
UNIQUE_MARKER_P="UNIQUE_NO_PROTOCOL_MARKER_$$"
printf '# Project Docs\n%s\nNo protocol section here.\n' "$UNIQUE_MARKER_P" > "$PROJECT_DIR_P/CLAUDE.md"
# Capture the prompt sent to claude using a recording mock
MOCK_CLAUDE_DIR_P=$(mktemp -d)
cat > "$MOCK_CLAUDE_DIR_P/claude" <<'MOCKEOF'
#!/usr/bin/env bash
PROMPT_FILE=$(dirname "$0")/prompt.txt
cat > "$PROMPT_FILE"
printf '## vps-log-review\nAdd pattern\n## AGENTS.md\nno update needed\n## Journal\nno update needed\n'
exit 0
MOCKEOF
chmod +x "$MOCK_CLAUDE_DIR_P/claude"
INPUT=$(jq -n --arg cwd "$PROJECT_DIR_P" '{"stop_hook_active": false, "transcript_path": "/dev/null", "cwd": $cwd}')
printf "N\n" | echo "$INPUT" | PATH="$MOCK_CLAUDE_DIR_P:$PATH" SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" bash "$POST_SESSION" 2>/dev/null
if [ -f "$MOCK_CLAUDE_DIR_P/prompt.txt" ] && ! grep -q "$UNIQUE_MARKER_P" "$MOCK_CLAUDE_DIR_P/prompt.txt"; then
  pass "post-session: project CLAUDE.md without Self-Improvement Protocol → content not in prompt"
else
  fail "post-session: project CLAUDE.md without Self-Improvement Protocol → content not in prompt" \
       "prompt contained unexpected project CLAUDE.md content"
fi
rm -f "$PENDING_P" "$SIGNALS_P"
rm -rf "$PROJECT_DIR_P" "$MOCK_CLAUDE_DIR_P"

# Test P8: deferred drafts are isolated by cwd, so one worktree cannot overwrite another
REVIEW_DIR_P=$(mktemp -d)
SIGNALS_DIR_P=$(mktemp -d)
PROJECT_ONE_P=$(mktemp -d)
PROJECT_TWO_P=$(mktemp -d)
INPUT=$(jq -n --arg transcript "/tmp/session-one.jsonl" '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}, "transcript_path": $transcript}')
SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_P" run_hook "$TRACK" "$INPUT"
INPUT=$(jq -n --arg transcript "/tmp/session-two.jsonl" '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}, "transcript_path": $transcript}')
SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_P" run_hook "$TRACK" "$INPUT"
setup_mock_claude "## vps-log-review\nAdd new pattern"
INPUT=$(jq -n --arg cwd "$PROJECT_ONE_P" --arg transcript "/tmp/session-one.jsonl" '{"stop_hook_active": false, "cwd": $cwd, "transcript_path": $transcript}')
printf "N\n" | echo "$INPUT" | PATH="$MOCK_CLAUDE_DIR:$PATH" SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_P" SESSION_REVIEW_DIR_OVERRIDE="$REVIEW_DIR_P" bash "$POST_SESSION" 2>/dev/null >/dev/null
INPUT=$(jq -n --arg cwd "$PROJECT_TWO_P" --arg transcript "/tmp/session-two.jsonl" '{"stop_hook_active": false, "cwd": $cwd, "transcript_path": $transcript}')
printf "N\n" | echo "$INPUT" | PATH="$MOCK_CLAUDE_DIR:$PATH" SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_P" SESSION_REVIEW_DIR_OVERRIDE="$REVIEW_DIR_P" bash "$POST_SESSION" 2>/dev/null >/dev/null
cleanup_mock_claude
PENDING_FILE_COUNT=$(find "$REVIEW_DIR_P" -maxdepth 1 -type f | wc -l | tr -d ' ')
if [ "$PENDING_FILE_COUNT" -eq 2 ]; then
  pass "post-session: deferred drafts are isolated by cwd"
else
  fail "post-session: deferred drafts are isolated by cwd" \
       "expected 2 pending draft files, got $PENDING_FILE_COUNT"
fi
rm -rf "$REVIEW_DIR_P" "$SIGNALS_DIR_P" "$PROJECT_ONE_P" "$PROJECT_TWO_P"

# Journal-dedupe tests share a recording mock that saves the prompt it receives
JOURNAL_NOTE="agentic-dev-journal was already invoked this session"
setup_recording_claude() {
  MOCK_CLAUDE_DIR_P=$(mktemp -d)
  cat > "$MOCK_CLAUDE_DIR_P/claude" <<'MOCKEOF'
#!/usr/bin/env bash
PROMPT_FILE=$(dirname "$0")/prompt.txt
cat > "$PROMPT_FILE"
printf '## vps-log-review\nAdd pattern\n## AGENTS.md\nno update needed\n## Journal\nno update needed\n'
exit 0
MOCKEOF
  chmod +x "$MOCK_CLAUDE_DIR_P/claude"
}
run_post_session_recorded() {
  local skills_dir="$1"
  INPUT=$(jq -n '{"stop_hook_active": false, "transcript_path": "/dev/null"}')
  OUTPUT=$(printf "N\n" | echo "$INPUT" | PATH="$MOCK_CLAUDE_DIR_P:$PATH" SIGNALS_OVERRIDE="$SIGNALS_P" PENDING_OVERRIDE="$PENDING_P" SKILLS_DIR_OVERRIDE="$skills_dir" bash "$POST_SESSION" 2>/dev/null)
}
SKILLS_DIR_P=$(mktemp -d)
mkdir -p "$SKILLS_DIR_P/vps-log-review" "$SKILLS_DIR_P/agentic-dev-journal"
printf '# VPS\n## Self-Improvement Protocol\nSave lessons.\n' > "$SKILLS_DIR_P/vps-log-review/SKILL.md"
printf '# Journal\nJOURNAL_SKILL_BODY_MARKER\n' > "$SKILLS_DIR_P/agentic-dev-journal/SKILL.md"

# Test P9: journal signal present → note in prompt, journal skill not offered as a target
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
printf 'vps-log-review\nagentic-dev-journal\n' > "$SIGNALS_P"
setup_recording_claude
run_post_session_recorded "$SKILLS_DIR_P"
if grep -q "$JOURNAL_NOTE" "$MOCK_CLAUDE_DIR_P/prompt.txt" 2>/dev/null \
   && ! grep -q "JOURNAL_SKILL_BODY_MARKER" "$MOCK_CLAUDE_DIR_P/prompt.txt"; then
  pass "post-session: journal signal → dedupe note in prompt, journal skill not a target"
else
  fail "post-session: journal signal → dedupe note in prompt, journal skill not a target" \
       "prompt: $(cat "$MOCK_CLAUDE_DIR_P/prompt.txt" 2>/dev/null || echo 'missing')"
fi
rm -f "$PENDING_P" "$SIGNALS_P"
rm -rf "$MOCK_CLAUDE_DIR_P"

# Test P10: no journal signal → note absent from prompt
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "vps-log-review" > "$SIGNALS_P"
setup_recording_claude
run_post_session_recorded "$SKILLS_DIR_P"
if [ -f "$MOCK_CLAUDE_DIR_P/prompt.txt" ] && ! grep -q "$JOURNAL_NOTE" "$MOCK_CLAUDE_DIR_P/prompt.txt"; then
  pass "post-session: no journal signal → dedupe note absent"
else
  fail "post-session: no journal signal → dedupe note absent" \
       "prompt: $(cat "$MOCK_CLAUDE_DIR_P/prompt.txt" 2>/dev/null || echo 'missing')"
fi
rm -f "$PENDING_P" "$SIGNALS_P"
rm -rf "$MOCK_CLAUDE_DIR_P"

# Test P11: journal is the only signal → no review runs (it is a marker, not a review trigger)
PENDING_P=$(mktemp)
SIGNALS_P=$(mktemp)
echo "agentic-dev-journal" > "$SIGNALS_P"
setup_recording_claude
run_post_session_recorded "$SKILLS_DIR_P"
if [ ! -f "$MOCK_CLAUDE_DIR_P/prompt.txt" ] && [ -z "$OUTPUT" ]; then
  pass "post-session: journal-only signal → no review"
else
  fail "post-session: journal-only signal → no review" \
       "claude was called or output shown: '$OUTPUT'"
fi
rm -f "$PENDING_P" "$SIGNALS_P"
rm -rf "$MOCK_CLAUDE_DIR_P" "$SKILLS_DIR_P"

# ---------------------------------------------------------------------------
# pre-run.sh pending.md injection tests
# ---------------------------------------------------------------------------

# Test R1: recent pending.md → injected with instruction
PENDING_R=$(mktemp)
printf '## vps-log-review\nAdd new pattern\n' > "$PENDING_R"
TMPDIR_R=$(mktemp -d)
INPUT=$(jq -n --arg cwd "$TMPDIR_R" '{"cwd": $cwd}')
OUTPUT=$(echo "$INPUT" | PENDING_FILE_OVERRIDE="$PENDING_R" bash "$PRE_RUN" 2>/dev/null)
if echo "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null | grep -q "pending session review"; then
  pass "pre-run: recent pending.md → injected with instruction"
else
  fail "pre-run: recent pending.md → injected with instruction" \
       "output=$(echo "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || echo 'no json')"
fi
rm -f "$PENDING_R"
rm -rf "$TMPDIR_R"

# Test R2: pending.md older than 7 days → age warning in context
PENDING_R=$(mktemp)
printf 'old draft content\n' > "$PENDING_R"
touch -d "8 days ago" "$PENDING_R"
TMPDIR_R=$(mktemp -d)
INPUT=$(jq -n --arg cwd "$TMPDIR_R" '{"cwd": $cwd}')
OUTPUT=$(echo "$INPUT" | PENDING_FILE_OVERRIDE="$PENDING_R" bash "$PRE_RUN" 2>/dev/null)
if echo "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null | grep -q "days old"; then
  pass "pre-run: old pending.md → age warning in context"
else
  fail "pre-run: old pending.md → age warning in context" \
       "output=$(echo "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || echo 'no json')"
fi
rm -f "$PENDING_R"
rm -rf "$TMPDIR_R"

# Test R3: no pending.md → no pending injection in context
PENDING_R="/tmp/nonexistent-pending-$$"
TMPDIR_R=$(mktemp -d)
INPUT=$(jq -n --arg cwd "$TMPDIR_R" '{"cwd": $cwd}')
OUTPUT=$(echo "$INPUT" | PENDING_FILE_OVERRIDE="$PENDING_R" bash "$PRE_RUN" 2>/dev/null)
CONTEXT=$(echo "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || echo "")
if [ -z "$CONTEXT" ] || ! echo "$CONTEXT" | grep -q "pending session review"; then
  pass "pre-run: no pending.md → no pending injection"
else
  fail "pre-run: no pending.md → no pending injection" \
       "context unexpectedly contains pending content"
fi
rm -rf "$TMPDIR_R"

# Test R4: pre-run injects only the pending draft for the current cwd
REVIEW_DIR_R=$(mktemp -d)
SIGNALS_DIR_R=$(mktemp -d)
PROJECT_ONE_R=$(mktemp -d)
PROJECT_TWO_R=$(mktemp -d)
INPUT=$(jq -n --arg transcript "/tmp/session-r1.jsonl" '{"tool_name": "Skill", "tool_input": {"skill": "vps-log-review"}, "transcript_path": $transcript}')
SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_R" run_hook "$TRACK" "$INPUT"
setup_mock_claude "## vps-log-review\nProject one draft"
INPUT=$(jq -n --arg cwd "$PROJECT_ONE_R" --arg transcript "/tmp/session-r1.jsonl" '{"stop_hook_active": false, "cwd": $cwd, "transcript_path": $transcript}')
printf "N\n" | echo "$INPUT" | PATH="$MOCK_CLAUDE_DIR:$PATH" SIGNALS_DIR_OVERRIDE="$SIGNALS_DIR_R" SESSION_REVIEW_DIR_OVERRIDE="$REVIEW_DIR_R" bash "$POST_SESSION" 2>/dev/null >/dev/null
cleanup_mock_claude
INPUT=$(jq -n --arg cwd "$PROJECT_ONE_R" '{"cwd": $cwd}')
OUTPUT_ONE=$(echo "$INPUT" | SESSION_REVIEW_DIR_OVERRIDE="$REVIEW_DIR_R" bash "$PRE_RUN" 2>/dev/null)
INPUT=$(jq -n --arg cwd "$PROJECT_TWO_R" '{"cwd": $cwd}')
OUTPUT_TWO=$(echo "$INPUT" | SESSION_REVIEW_DIR_OVERRIDE="$REVIEW_DIR_R" bash "$PRE_RUN" 2>/dev/null)
CONTEXT_ONE=$(echo "$OUTPUT_ONE" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || echo "")
CONTEXT_TWO=$(echo "$OUTPUT_TWO" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null || echo "")
if echo "$CONTEXT_ONE" | grep -q "Project one draft" && ! echo "$CONTEXT_TWO" | grep -q "Project one draft"; then
  pass "pre-run: injects only the current cwd pending draft"
else
  fail "pre-run: injects only the current cwd pending draft" \
       "context_one='$CONTEXT_ONE' context_two='$CONTEXT_TWO'"
fi
rm -rf "$REVIEW_DIR_R" "$SIGNALS_DIR_R" "$PROJECT_ONE_R" "$PROJECT_TWO_R"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

# Config C1: Claude fragment registers PostToolUse tracker
if jq -e '
  any(.hooks.PostToolUse[]?.hooks[]?; .command == "bash /home/sirrasel/claude-projects/dev-ai-config/hooks/track-session.sh")
' "$CLAUDE_SETTINGS_FRAGMENT" >/dev/null 2>&1; then
  pass "config: Claude fragment registers track-session PostToolUse hook"
else
  fail "config: Claude fragment registers track-session PostToolUse hook" \
       "track-session.sh is not registered in claude/hooks/settings-fragment.json"
fi

# Config C2: Claude fragment registers Stop hook for post-session review
if jq -e '
  any(.hooks.Stop[]?.hooks[]?; .command == "bash /home/sirrasel/claude-projects/dev-ai-config/hooks/post-session.sh")
' "$CLAUDE_SETTINGS_FRAGMENT" >/dev/null 2>&1; then
  pass "config: Claude fragment registers post-session Stop hook"
else
  fail "config: Claude fragment registers post-session Stop hook" \
       "post-session.sh is not registered in claude/hooks/settings-fragment.json"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"

if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
exit 0
