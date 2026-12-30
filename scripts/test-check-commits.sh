#!/usr/bin/env bash
# Shows what scripts/check-commits.sh refuses and accepts, in a repository of its own with an
# invented identity.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
failed=0

# Nothing of the computer's own git setup or identity reaches the scratch repository.
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

owner=(env GIT_AUTHOR_NAME=Owner GIT_AUTHOR_EMAIL=owner@example.com
  GIT_COMMITTER_NAME=Owner GIT_COMMITTER_EMAIL=owner@example.com)
agent=(env GIT_AUTHOR_NAME=Agent GIT_AUTHOR_EMAIL=agent@example.com
  GIT_COMMITTER_NAME=Agent GIT_COMMITTER_EMAIL=agent@example.com)

repo="$scratch/repo"
mkdir -p "$repo/scripts" "$repo/.githooks"
git -C "$repo" init -q
"${owner[@]}" git -C "$repo" commit -q --allow-empty -m "First"
start="$(git -C "$repo" rev-parse HEAD)"
"${agent[@]}" git -C "$repo" commit -q --allow-empty -m "From before the script"

cp "$here/check-commits.sh" "$repo/scripts/"
cp "$here/../.githooks/commit-msg" "$repo/.githooks/"
check() { "$repo/scripts/check-commits.sh" "$@"; }
check "$start" > /dev/null || { echo "refused: history from before the script" >&2; failed=1; }

env -u CLAUDE_CODE_REMOTE "$repo/scripts/check-commits.sh" --setup
git -C "$repo" add -A
git -C "$repo" commit -q -m "Add the check"
base="$(git -C "$repo" rev-parse HEAD)"

expect() { # accepted|refused NAME ENVIRONMENT... -- GIT_COMMIT_ARGUMENTS...
  local want="$1" name="$2" got=accepted
  shift 2
  local environment=()
  while [ "$1" != -- ]; do environment+=("$1"); shift; done
  shift
  # As CI reads it, from a commit made without the hook.
  git -C "$repo" reset -q --hard "$base"
  env ${environment[@]+"${environment[@]}"} git -C "$repo" -c core.hooksPath=/dev/null commit -q --allow-empty "$@"
  check "$base" > /dev/null 2>&1 || got=refused
  if [ "$got" != "$want" ]; then echo "not $want in CI: $name" >&2; failed=1; fi

  git -C "$repo" reset -q --hard "$base"
  got=accepted
  env ${environment[@]+"${environment[@]}"} git -C "$repo" commit -q --allow-empty "$@" 2>/dev/null || got=refused
  # The hook refuses GitHub as committer, which only GitHub itself is: it runs no hooks.
  if [ "$name" != "GitHub as committer" ] && [ "$got" != "$want" ]; then
    echo "not $want by the hook: $name" >&2
    failed=1
  fi
}

expect accepted "the identity" -- -m "Change"
expect accepted "GitHub as committer" GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com -- -m "Change"
expect accepted "prose that names a session line" -- -m 'Refuse a "Claude-Session:" line'
expect refused "another author" GIT_AUTHOR_NAME=Agent GIT_AUTHOR_EMAIL=agent@example.com -- -m "Change"
expect refused "another author by flag" -- --author='Agent <agent@example.com>' -m "Change"
expect refused "another committer" GIT_COMMITTER_NAME=Agent GIT_COMMITTER_EMAIL=agent@example.com -- -m "Change"
expect refused "another email" GIT_AUTHOR_EMAIL=other@example.com -- -m "Change"
expect refused "a co-author" -- -m "Change" -m "Co-Authored-By: Agent <agent@example.com>"
expect refused "a session trailer" -- -m "Change" -m "Claude-Session: https://example.com/1"
expect refused "a session link" -- -m "Change" -m "https://claude.ai/code/session_1"
expect accepted "a body line that starts with requested by" -- -m "Change" -m "requested by its cursor."
expect refused "a requested-by line" -- -m "Change" -m "Requested by: someone"
expect refused "a generated-by line" -- -m "Change" -m "Generated with [Claude Code](https://example.com)"

# A commit from before the script keeps its author, but a squash merge would carry its message.
git -C "$repo" reset -q --hard "$start"
"${agent[@]}" git -C "$repo" commit -q --allow-empty -m "Old work" -m "Claude-Session: https://example.com/1"
old="$(git -C "$repo" rev-parse HEAD)"
"${owner[@]}" git -C "$repo" -c core.hooksPath=/dev/null merge -q --no-ff -m "Take main" "$base"
if check "$base" > /dev/null 2>&1; then echo "not refused: an old commit's session line ($old)" >&2; failed=1; fi

# Removing the script from the tree doesn't lift the rule from the commit that removes it.
git -C "$repo" reset -q --hard "$base"
cp "$repo/scripts/check-commits.sh" "$scratch/kept.sh"
git -C "$repo" rm -q --cached scripts/check-commits.sh
"${agent[@]}" git -C "$repo" -c core.hooksPath=/dev/null commit -q -m "Remove the check"
if check "$base" > /dev/null 2>&1; then echo "not refused: removing the script" >&2; failed=1; fi

# Nor from a commit made while it is gone, before another puts it back.
"${agent[@]}" git -C "$repo" -c core.hooksPath=/dev/null commit -q --allow-empty -m "Work without it"
git -C "$repo" add scripts/check-commits.sh
"${owner[@]}" git -C "$repo" commit -q -m "Put the check back"
if check "$base" > /dev/null 2>&1; then echo "not refused: a commit made without the script" >&2; failed=1; fi

[ "$failed" -eq 0 ] && echo "The commit check refuses what it should."
exit "$failed"
