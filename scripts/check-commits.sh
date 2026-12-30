#!/usr/bin/env bash
# Refuses a commit that isn't made as the author of the repository's first commit, or whose
# message credits anyone else or links an agent session.
#
#   scripts/check-commits.sh BASE [HEAD]        the commits in BASE..HEAD, as CI runs it
#   scripts/check-commits.sh --commit-msg FILE  the commit being made, as .githooks/commit-msg does
#   scripts/check-commits.sh --setup            set this clone's identity and hooks
#
# A commit's author and committer are checked when this script is anywhere in its history:
# history from before it is left as it is. Its message is also checked when HEAD holds the script,
# since a squash merge carries it to main. GitHub may be the committer, as it is for a squash merge.
set -euo pipefail
cd "$(dirname "$0")/.."

script=scripts/check-commits.sh
github_name=GitHub
github="$github_name <noreply@github.com>"

# The one identity, as "Name <email>", read from history so that no file holds it.
identity_of() { # COMMIT
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo "This clone is shallow, so it lacks the first commit. Run git fetch --unshallow." >&2
    exit 2
  fi
  git log --first-parent --max-parents=0 --format='%an <%ae>' "$1"
}

message_problems() { # IDENTITY, with the message on standard input
  local message line others
  message="$(cat)"
  others="$(grep -iE '^co-authored-by:' <<< "$message" | while IFS= read -r line; do
    [[ "${line#*: }" == "$1" ]] || echo "$line"
  done || true)"
  if [ -n "$others" ]; then echo "credits a co-author: $(head -n 1 <<< "$others")"; fi
  if grep -qiE '^claude-session:|claude\.ai/code/(session_|project/)' <<< "$message"; then
    echo "links an agent session"
  fi
  if grep -qiE '^[^[:alnum:]]*(generated (with|by) \[?claude|requested by(:| \*\*))' <<< "$message"; then
    echo "carries an attribution line"
  fi
}

case "${1:-}" in
  --setup)
    # First, so that a fetch that fails leaves a hook that refuses rather than no hook.
    git config core.hooksPath .githooks
    if [ "$(git rev-parse --is-shallow-repository)" = true ]; then git fetch -q --unshallow; fi
    identity="$(identity_of HEAD)"
    email="${identity##*<}"
    git config user.name "${identity% <*}"
    git config user.email "${email%>}"
    # A cloud session signs with the agent's own key, which doesn't vouch for this identity.
    if [ "${CLAUDE_CODE_REMOTE:-}" = true ]; then git config commit.gpgsign false; fi
    exit 0
    ;;
  --commit-msg)
    identity="$(identity_of HEAD)"
    problems=""
    for role in AUTHOR COMMITTER; do
      ident="$(git var "GIT_${role}_IDENT")"
      ident="${ident%>*}>"
      if [ "$ident" != "$identity" ]; then
        problems+="The $(tr '[:upper:]' '[:lower:]' <<< "$role") is $ident."$'\n'
      fi
    done
    found="$(sed '/^# -* >8 -*$/,$d' "$2" | git stripspace --strip-comments | message_problems "$identity")"
    # shellcheck disable=SC2001  # One prefix to each line.
    if [ -n "$found" ]; then problems+="$(sed 's/^/The message /' <<< "$found")"$'\n'; fi
    if [ -n "$problems" ]; then
      printf '%s' "$problems" >&2
      echo "Commits here are made as $identity. Run $script --setup, then commit again." >&2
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
# The base's history, so a change can't bring its own first commit and pass itself.
identity="$(identity_of "$base")"
# Assigned first, so a BASE git can't find stops the script.
commits="$(git rev-list "$base..$head")"

# Whether the script is anywhere in the commit's history, so that taking it out lifts nothing.
held() { # COMMIT
  [ -n "$(git rev-list -1 --full-history "$1" -- "$script")" ]
}

carried=false
if git cat-file -e "$head:$script" 2>/dev/null; then carried=true; fi

failed=0
for commit in $commits; do
  identified=false
  if held "$commit"; then identified=true; elif [ "$carried" = false ]; then continue; fi
  author="$(git log -1 --format='%an <%ae>' "$commit")"
  committer="$(git log -1 --format='%cn <%ce>' "$commit")"
  found="$(
    if [ "$identified" = true ]; then
      if [ "$author" != "$identity" ]; then echo "has the author $author"; fi
      if [ "$committer" != "$identity" ] && [ "$committer" != "$github" ]; then
        echo "has the committer $committer"
      fi
    fi
    git log -1 --format=%B "$commit" | message_problems "$identity"
  )"
  if [ -n "$found" ]; then
    # shellcheck disable=SC2001  # One prefix to each line.
    sed "s/^/Commit ${commit:0:12} /" <<< "$found" >&2
    failed=1
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "Commits here are made as $identity, with no co-author or session lines." >&2
  echo "Never force-push: make the commits again on a new branch and open the pull request from it." >&2
  exit 1
fi
echo "Every commit checked in $base..$head is made as $identity."
