# Every commit is made as the repository's first author

## Context

Agent sessions come with a commit identity of their own and add co-author and session lines. A written rule didn't stop them: history holds commits made as an agent.

## Decision

`scripts/check-commits.sh` decides. It accepts a commit whose author and committer are the author of the repository's first commit, or GitHub as committer for what GitHub merges, and whose message credits nobody else and links no agent session. A check that CI already requires runs it on a pull request's commits and on a push to main. `.githooks/commit-msg` runs it as a commit is made, and `.claude/settings.json` sets the identity and the hook when a session starts.

## Consequences

- The identity is read from history, so no file holds an address and no change can name a new one.
- History from before the script is left as it is, and so is a branch until it takes the script from main.
- A commit made in a cloud session is unsigned: the session's key belongs to the agent.
- A session that works in several repositories at once may not run the session hook. The check in CI still refuses its commits.
- Anyone else's commits are refused. Taking one means changing the check.

## Sources

- The script, and `scripts/test-check-commits.sh`, which shows what it refuses.
- The maintainer's rule that commits are only ever made as them.
