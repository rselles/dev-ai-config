#!/usr/bin/env bash
set -uo pipefail

for tool in jq python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "pre-commit.sh: $tool is required but not installed" >&2
    exit 1
  fi
done

# Read stdin JSON
INPUT=$(cat)

# Skip the parser for the many commands that cannot be a commit
case "$INPUT" in
  *git*commit*) ;;
  *) exit 0 ;;
esac

if ! CALLS=$(echo "$INPUT" | python3 "$(dirname "$0")/git-calls.py" commit); then
  echo "pre-commit.sh: could not read the command, so the commit was not checked" >&2
  exit 1
fi
if [ -z "$CALLS" ]; then exit 0; fi

while IFS= read -r CALL; do

DIR=$(echo "$CALL" | jq -r '.dir // empty')

# Branch check — use override for testing, otherwise detect
if [ -n "${HOOK_BRANCH_OVERRIDE:-}" ]; then
  BRANCH="$HOOK_BRANCH_OVERRIDE"
elif [ -z "$DIR" ]; then
  echo "Commit blocked: can't tell which repo this commits to. Use a literal path: git -C /path/to/repo commit" >&2
  exit 2
else
  BRANCH=$(echo "$CALL" | jq -r '.branch // empty')
  [ -z "$BRANCH" ] && BRANCH=$(git -C "$DIR" branch --show-current 2>/dev/null || echo "")
fi

if [ "$BRANCH" = "main" ] || [ "$BRANCH" = "master" ]; then
  echo "Commits to '$BRANCH' are blocked. Create a feature branch first." >&2
  exit 2
fi

SUBJECT=$(echo "$CALL" | jq -r '.subject // empty')
# No -m, or text only the shell can work out -> conservative, pass through
if [ -z "$SUBJECT" ]; then continue; fi

# Length check
if [ "${#SUBJECT}" -gt 50 ]; then
  echo "Commit subject too long (${#SUBJECT} chars, max 50): '$SUBJECT'" >&2
  exit 2
fi

# Mood check
FIRST_WORD="${SUBJECT%% *}"
ALLOWLIST="Add Fix Update Remove Refactor Move Rename Set Use Make Create Delete Merge Revert Release Bump Upgrade Drop Seed Wire Address Process Implement Configure Enable Disable Replace Extract Introduce Simplify Improve Optimize Prevent Enforce Validate Normalize Initialize Override Integrate Deprecate Inline"

ALLOWED=0
for WORD in $ALLOWLIST; do
  if [ "$FIRST_WORD" = "$WORD" ]; then ALLOWED=1; break; fi
done

if [ "$ALLOWED" -eq 0 ]; then
  if echo "$FIRST_WORD" | grep -qiE 'ed$'; then
    echo "Commit subject appears to use past tense ('$FIRST_WORD'). Use imperative mood (e.g., 'Add' not 'Added')." >&2
    exit 2
  fi
  if echo "$FIRST_WORD" | grep -qiE 'ing$'; then
    echo "Commit subject appears to use gerund ('$FIRST_WORD'). Use imperative mood (e.g., 'Add' not 'Adding')." >&2
    exit 2
  fi
fi

done <<< "$CALLS"

# Co-Authored-By advisory (non-blocking)
if ! echo "$INPUT" | grep -q "Co-Authored-By"; then
  printf '{"hookSpecificOutput":{"additionalContext":"Advisory: commit message is missing a Co-Authored-By line. Consider adding one (e.g., Co-Authored-By: claude-sonnet-4-6 <noreply@anthropic.com>)."}}\n'
fi

exit 0
