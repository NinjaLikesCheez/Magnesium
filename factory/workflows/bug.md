---
name: Fix a bug
does: reproduces and fixes a reported regression
starts: a failure is reported in the app or tests
done: the check passes and an independent reviewer has no open findings
---
# Fix a bug

## Build
- By: builder
- Uses: check

Reproduce with a synthetic fixture. Show a failing test, fix the cause in the owning target and verify the original scenario. Run `./factory/check.sh` and record the result.

## Review
- By: reviewer
- Next: build, when a correction is needed
- Next: decision, when checks and review are clear

Follow the Code Review Rules in `AGENTS.md`. Verify the evidence for the original request.

## Decision
- By: person
- Next: end

The maintainer decides whether to merge. Distribution is separate.
