---
name: Maintain the project
does: repairs one stale instruction or broken check
starts: the Magnesium weekly upkeep automation runs or a maintainer requests a maintenance pass
done: the check passes and an independent reviewer has no open findings
---
# Maintain the project

## Build
- By: builder
- Uses: check

Compare recent changes with AGENTS.md and CI. Run the OpenFactory audit. Correct one verified inconsistency. If nothing needs repair, report the evidence and leave the tree untouched. Run `./factory/check.sh` and record the result.

## Review
- By: reviewer
- Next: build, when a correction is needed
- Next: decision, when checks and review are clear

Follow the Code Review Rules in `AGENTS.md`. Verify the evidence for the original request.

## Decision
- By: person
- Next: end

The maintainer decides whether to merge. Distribution is separate.
