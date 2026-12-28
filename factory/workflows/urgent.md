---
name: Contain a regression
does: limits damage from a critical failure
starts: a regression risks data loss or prevents use
done: the check passes and an independent reviewer has no open findings
---
# Contain a regression

## Build
- By: builder
- Uses: check

Reproduce with mocks and propose the smallest reversible fix. Never contact live daemons or change user data. Document the risk and recovery steps for the maintainer. Run `./factory/check.sh` and record the result.

## Review
- By: reviewer
- Next: build, when a correction is needed
- Next: decision, when checks and review are clear

Follow the Code Review Rules in `AGENTS.md`. Verify the evidence for the original request.

## Decision
- By: person
- Next: end

The maintainer decides whether to merge. Distribution is separate.
