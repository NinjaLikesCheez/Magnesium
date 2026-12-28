---
name: Where it runs
does: is what people use, so a mistake here reaches them
kind: service
asks: yes
---
# Where it runs

The app runs on iOS and controls remote daemons. CI builds for the simulator. No release or rollback command is defined in CI.

For a signed build or distribution, the maintainer chooses the device or channel, verifies the previous build is available and decides how to recover saved server settings. Never use a real daemon as a test fixture.
