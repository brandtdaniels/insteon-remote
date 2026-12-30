#!/usr/bin/env bash
# Shows what scripts/check-commits.sh refuses and accepts, in a repository of its own.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
failed=0

# Nothing of the computer's own git setup or identity reaches the scratch repository.
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL CLAUDE_CODE_REMOTE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# A gh that says who is signed in, and who GitHub has as the first commit's author.
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" <<'GH'
#!/bin/sh
if [ "$2" = user ]; then echo "$FAKE_LOGIN"; else echo owner-login; fi
GH
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH" FAKE_LOGIN=someone-else

person=(env GIT_AUTHOR_NAME=Owner GIT_AUTHOR_EMAIL=owner@example.com
  GIT_COMMITTER_NAME=Owner GIT_COMMITTER_EMAIL=owner@example.com)
agent=(env GIT_AUTHOR_NAME=Claude GIT_AUTHOR_EMAIL=noreply@anthropic.com
  GIT_COMMITTER_NAME=Claude GIT_COMMITTER_EMAIL=noreply@anthropic.com)

repo="$scratch/repo"
mkdir -p "$repo/scripts" "$repo/.githooks"
git -C "$repo" init -q
"${person[@]}" git -C "$repo" commit -q --allow-empty -m "First"
start="$(git -C "$repo" rev-parse HEAD)"
# Dated well before the script arrives.
GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" GIT_AUTHOR_NAME=Claude GIT_AUTHOR_EMAIL=noreply@anthropic.com \
  GIT_COMMITTER_NAME=Claude GIT_COMMITTER_EMAIL=noreply@anthropic.com \
  git -C "$repo" commit -q --allow-empty -m "Old work"
old="$(git -C "$repo" rev-parse HEAD)"

cp "$here/check-commits.sh" "$repo/scripts/"
cp "$here/../.githooks/commit-msg" "$repo/.githooks/"
check() { "$repo/scripts/check-commits.sh" "$@"; }

check --setup
if git -C "$repo" config user.name > /dev/null; then echo "another person got the owner's identity" >&2; failed=1; fi
FAKE_LOGIN=owner-login check --setup
if [ "$(git -C "$repo" config user.email)" != owner@example.com ]; then
  echo "the owner's identity isn't set" >&2
  failed=1
fi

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
  if [ "$got" != "$want" ]; then echo "not $want by the hook: $name" >&2; failed=1; fi
}

expect accepted "the owner" -- -m "Change"
expect accepted "another person" -- --author='Someone <someone@example.com>' -m "Change"
expect accepted "a person called Claude" -- --author='Claude Martin <claude@example.com>' -m "Change"
expect accepted "a person's GitHub address" -- --author='Claude <1+claude@users.noreply.github.com>' -m "Change"
expect accepted "a bot that is no AI" -- --author='dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>' -m "Change"
expect accepted "GitHub as committer" GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com -- -m "Change"
expect accepted "a person as co-author" -- -m "Change" -m "Co-authored-by: Someone <someone@example.com>"
expect accepted "prose that names a session line" -- -m 'Refuse a "Claude-Session:" line'
expect refused "Claude as author" -- --author='Claude <noreply@anthropic.com>' -m "Change"
expect refused "Claude as committer" GIT_COMMITTER_NAME=Claude GIT_COMMITTER_EMAIL=noreply@anthropic.com -- -m "Change"
expect refused "Claude by name" -- --author='Claude Opus 5 <agent@example.com>' -m "Change"
expect refused "the Copilot agent" -- --author='Copilot <198982749+Copilot@users.noreply.github.com>' -m "Change"
expect refused "an AI bot" -- --author='devin-ai-integration[bot] <1+devin-ai-integration[bot]@users.noreply.github.com>' -m "Change"
expect refused "aider" -- --author='Someone (aider) <someone@example.com>' -m "Change"
expect refused "an AI co-author" -- -m "Change" -m "Co-Authored-By: Claude <noreply@anthropic.com>"
expect refused "a session trailer" -- -m "Change" -m "Claude-Session: https://example.com/1"
expect refused "a session link" -- -m "Change" -m "https://claude.ai/code/session_1"
expect refused "a generated-by line" -- -m "Change" -m "Generated with [Claude Code](https://example.com)"

# Commits from before the script stay, even in a range that reaches them.
git -C "$repo" reset -q --hard "$base"
check "$start" "$old" > /dev/null 2>&1 && { echo "not refused: a range with no script at its base" >&2; failed=1; }
check "$base" "$old" > /dev/null || { echo "refused: a commit from before the script" >&2; failed=1; }
"${person[@]}" git -C "$repo" merge -q --no-ff --allow-unrelated-histories -m "Merge" "$old" 2>/dev/null || true
"${agent[@]}" git -C "$repo" -c core.hooksPath=/dev/null commit -q --allow-empty -m "New work"
if check "$base" > /dev/null 2>&1; then echo "not refused: new work beside old" >&2; failed=1; fi

[ "$failed" -eq 0 ] && echo "The commit check refuses what it should."
exit "$failed"
