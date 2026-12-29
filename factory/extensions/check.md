---
name: The check
does: says whether the project works, and is the only way into the main branch
kind: check
---
# The check

Run `./factory/check.sh` from the repository root. It copies working sources and uses the committed package pins in `config/Package.resolved`. It leaves local signing settings behind, replaces the Sentry DSN assignment with `options.enabled = false` in the copy and builds with a disposable bundle ID. Xcode may require approval for changed macros. Allow space for fresh package downloads, DerivedData and an iOS simulator.

After building, the script launches the app and uses Vision to check the simulator screenshot. It then runs the Magnesium test plan, including the hosted app tests and all eight package test bundles. It deletes its temporary simulator and build directory on exit.

GitHub Actions runs lint, package tests, an unsigned app build and hosted tests in separate jobs. Check their results in `.github/workflows/ci.yml` runs. The screenshot check is local. Record flaky tests and fix their cause.
