---
name: Build a feature
does: implements a scoped change to Magnesium
starts: a requested outcome has acceptance criteria
done: the check passes and an independent reviewer has no open findings
---
# Build a feature

## Build
- By: builder
- Uses: check, design

Identify the owning target and implement the requested behavior. Exercise both daemon types where relevant. Check new screens at compact and regular widths. Run `./factory/check.sh` and record the result.

## Review
- By: reviewer
- Next: build, when a correction is needed
- Next: decision, when checks and review are clear

Follow the Code Review Rules in `AGENTS.md`. Verify the evidence for the original request.

## Decision
- By: person
- Next: end

The maintainer decides whether to merge. Distribution is separate.
