---
name: Review a change
does: reviews a patch without modifying it
starts: a change is ready for independent review
done: findings and unverified behavior have been reported
---
# Review a change

## Review
- By: reviewer
- Uses: check, design
- Next: end

Read the diff and the affected callers. Follow the Code Review Rules in `AGENTS.md`.
Check whether the tests would catch a regression. Return findings to the builder with a concrete reproduction.
