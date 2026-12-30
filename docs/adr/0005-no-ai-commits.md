# No AI tool authors a commit

## Context

Agent sessions come with a commit identity of their own and add co-author and session lines. A written rule didn't stop them: history holds commits made as an agent.

## Decision

`scripts/check-commits.sh` decides. It refuses a commit that an AI tool authored or committed, or whose message credits one or links its session, from anyone, forks included. Every other identity passes. A check that CI already requires runs it on a pull request's commits and on a push to main. `.githooks/commit-msg` runs it as a commit is made. `.claude/settings.json` turns that hook on when a session starts and, in the owner's clone, sets the owner's identity, so agent sessions commit as the owner. The owner is whoever GitHub has as the author of the first commit, so no file names anyone.

## Consequences

- An AI tool is known by its address, its bot account or its name. A new tool is added to the script.
- Commits dated before the script reached the base are left as they are, so that open branches can merge. A commit backdated on purpose passes: the check stops habits and defaults, not someone set on getting round it.
- A commit made in a cloud session is unsigned: the session's key belongs to the agent.
- A session that works in several repositories at once may not run the session hook. The check in CI still refuses its commits.

## Sources

- The script, and `scripts/test-check-commits.sh`, which shows what it refuses.
- The maintainer's aim that no commit is an AI's.
