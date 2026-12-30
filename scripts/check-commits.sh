#!/usr/bin/env bash
# Refuses a commit that an AI tool authored or committed, or whose message credits one or links
# its session. Anyone else's commits pass, from a fork too.
#
#   scripts/check-commits.sh BASE [HEAD]        the commits in BASE..HEAD, as CI runs it
#   scripts/check-commits.sh --commit-msg FILE  the commit being made, as .githooks/commit-msg does
#   scripts/check-commits.sh --setup            turn that hook on, and in the owner's clone set
#                                               the owner's identity
#
# A commit dated before BASE's history got this script is left as it is.
set -euo pipefail
cd "$(dirname "$0")/.."

script=scripts/check-commits.sh

# AI tools, as "Name <email>" reads: their addresses, their bot accounts and their names. A
# person who is only called Claude is none of these.
tools='claude|codex|copilot|chatgpt|gemini|cursor|devin|aider|jules'
ai_address='<(noreply@(anthropic\.com|openai\.com|aider\.chat)|cursoragent@cursor\.com)>'
ai_account="<([0-9]+\\+)?(copilot|[a-z0-9-]*($tools|amazon-q)[a-z0-9-]*\\[bot\\])@users\\.noreply\\.github\\.com>"
ai_name='^(claude (code|opus|sonnet|haiku|fable)[^<]*|github copilot|codex|chatgpt|cursor agent|devin ai|[^<]*\(aider\)) <'

is_ai() { # "Name <email>"
  grep -qiE -e "$ai_address" -e "$ai_account" -e "$ai_name" <<< "$1"
}

message_problems() { # with the message on standard input
  local message line author
  message="$(cat)"
  while IFS= read -r line; do
    author="${line#*:}"
    if is_ai "${author#"${author%%[![:space:]]*}"}"; then echo "credits an AI co-author: $line"; fi
  done < <(grep -iE '^co-authored-by:' <<< "$message" || true)
  if grep -qiE '^claude-session:|claude\.ai/code/(session_|project/)|chatgpt\.com/codex/' <<< "$message"; then
    echo "links an AI session"
  fi
  if grep -qiE "^[^[:alnum:]]*(generated (with|by) \\[?($tools)([^a-z'-]|\$)|requested by \\*\\*)" <<< "$message"; then
    echo "carries an AI attribution line"
  fi
}

# The owner is whoever GitHub has as the author of the first commit, so no file names anyone.
set_owner_identity() {
  local root login author identity email
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then git fetch -q --unshallow || return 0; fi
  root="$(git log --first-parent --max-parents=0 --format=%H HEAD)"
  login="$(gh api user --jq .login 2>/dev/null)" || return 0
  author="$(gh api "repos/{owner}/{repo}/commits/$root" --jq .author.login 2>/dev/null)" || return 0
  if [ -z "$login" ] || [ "$login" != "$author" ]; then return 0; fi
  identity="$(git log -1 --format='%an <%ae>' "$root")"
  email="${identity##*<}"
  git config user.name "${identity% <*}"
  git config user.email "${email%>}"
  # A cloud session signs with the agent's own key, which doesn't vouch for the owner.
  if [ "${CLAUDE_CODE_REMOTE:-}" = true ]; then git config commit.gpgsign false; fi
}

case "${1:-}" in
  --setup)
    git config core.hooksPath .githooks
    set_owner_identity
    exit 0
    ;;
  --commit-msg)
    problems=""
    for role in AUTHOR COMMITTER; do
      ident="$(git var "GIT_${role}_IDENT")"
      ident="${ident%>*}>"
      if is_ai "$ident"; then
        problems+="The $(tr '[:upper:]' '[:lower:]' <<< "$role") is an AI tool: $ident."$'\n'
      fi
    done
    found="$(sed '/^# -* >8 -*$/,$d' "$2" | git stripspace --strip-comments | message_problems)"
    # shellcheck disable=SC2001  # One prefix to each line.
    if [ -n "$found" ]; then problems+="$(sed 's/^/The message /' <<< "$found")"$'\n'; fi
    if [ -n "$problems" ]; then
      printf '%s' "$problems" >&2
      echo "Commit as a person, with no AI co-author or session lines. $script --setup helps." >&2
      exit 1
    fi
    exit 0
    ;;
  "" | -*)
    echo "usage: $script BASE [HEAD] | --commit-msg FILE | --setup" >&2
    exit 2
    ;;
esac

base="$1" head="${2:-HEAD}"
# When BASE's history got the script, in seconds. A BASE from before it checks everything.
since="$(git log --diff-filter=A --format=%ct "$base" -- "$script" | tail -n 1)"
# Assigned first, so a BASE git can't find stops the script.
commits="$(git rev-list "$base..$head")"

failed=0
for commit in $commits; do
  if [ "$(git log -1 --format=%ct "$commit")" -lt "${since:-0}" ]; then continue; fi
  author="$(git log -1 --format='%an <%ae>' "$commit")"
  committer="$(git log -1 --format='%cn <%ce>' "$commit")"
  found="$(
    if is_ai "$author"; then echo "has an AI author: $author"; fi
    if is_ai "$committer"; then echo "has an AI committer: $committer"; fi
    git log -1 --format=%B "$commit" | message_problems
  )"
  if [ -n "$found" ]; then
    # shellcheck disable=SC2001  # One prefix to each line.
    sed "s/^/Commit ${commit:0:12} /" <<< "$found" >&2
    failed=1
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "AI tools don't author commits here, and aren't credited in them." >&2
  echo "Never force-push: make the commits again on a new branch and open the pull request from it." >&2
  exit 1
fi
echo "No AI tool authored or is credited in $base..$head."
