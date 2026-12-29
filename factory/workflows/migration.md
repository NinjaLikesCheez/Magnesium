---
name: Migrate a module
does: moves one responsibility into a Swift package
starts: a dependency or ownership boundary needs to change
done: the check passes and an independent reviewer has no open findings
---
# Migrate a module

## Build
- By: builder
- Uses: check

Check the app and package copies for callers. Move one responsibility, preserve persisted settings and behavior, update manifests and regenerate the project. Document how to revert the step. Run `./factory/check.sh` and record the result.

## Review
- By: reviewer
- Next: build, when a correction is needed
- Next: decision, when checks and review are clear

Follow the Code Review Rules in `AGENTS.md`. Verify the evidence for the original request.

## Decision
- By: person
- Next: end

The maintainer decides whether to merge. Distribution is separate.
