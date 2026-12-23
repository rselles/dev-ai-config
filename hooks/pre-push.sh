#!/usr/bin/env bash
# Runs the tests of every repo a command pushes from, and blocks the push if
# they fail. Exit 2 shows only stderr to the assistant, so messages go there.
set -uo pipefail

for tool in jq python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "pre-push.sh: $tool is required but not installed" >&2
    exit 1
  fi
done

INPUT=$(cat)

# Skip the parser for the many commands that cannot be a push
case "$INPUT" in
  *git*push*) ;;
  *) exit 0 ;;
esac

if ! CALLS=$(echo "$INPUT" | python3 "$(dirname "$0")/git-calls.py" push); then
  echo "pre-push.sh: could not read the command, so the push was not checked" >&2
  exit 1
fi

# The first `python` that runs in this repo: asdf's shim fails where no version
# is set, and such repos keep their own venv.
find_python() {
  local candidate
  for candidate in python .venv/bin/python venv/bin/python python3; do
    if (cd "$1" && "$candidate" -c "") >/dev/null 2>&1; then
      echo "$candidate"
      return
    fi
  done
}

CHECKED=""
while IFS= read -r CALL; do
  [ -z "$CALL" ] && continue
  DIR=$(echo "$CALL" | jq -r '.dir // empty')
  if [ -z "$DIR" ]; then
    echo "Push blocked: can't tell which repo this pushes from, so its tests were not run. Use a literal path: git -C /path/to/repo push" >&2
    exit 2
  fi
  DIR=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || echo "$DIR")

  case "$CHECKED" in *"|$DIR|"*) continue ;; esac
  CHECKED="$CHECKED|$DIR|"

  # Only Python/pytest projects are recognized so far.
  # No recognized test runner -> nothing to enforce, let the push through.
  if [ ! -f "$DIR/pyproject.toml" ] || [ ! -d "$DIR/tests" ] \
     || ! find "$DIR/tests" -maxdepth 3 -name "*.py" -print -quit 2>/dev/null | grep -q .; then
    continue
  fi

  PYTHON_BIN=$(find_python "$DIR")
  if [ -z "$PYTHON_BIN" ]; then
    echo "Push blocked: no working Python found in $DIR, so its tests were not run." >&2
    exit 2
  fi

  TEST_OUTPUT=$(cd "$DIR" && timeout 120 "$PYTHON_BIN" -m pytest 2>&1 </dev/null)
  TEST_EXIT=$?

  if [ "$TEST_EXIT" -ne 0 ]; then
    REASON="test suite failed (exit $TEST_EXIT)"
    [ "$TEST_EXIT" -eq 124 ] && REASON="test suite did not finish in 120 s"
    printf 'Push blocked: %s in %s\n\n%s\n' "$REASON" "$DIR" "$(echo "$TEST_OUTPUT" | tail -30)" >&2
    exit 2
  fi
done <<< "$CALLS"

exit 0
