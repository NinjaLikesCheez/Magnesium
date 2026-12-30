# Entire checkpoints for Magnesium

GitHub (`origin`) remains the default for code and pull requests. Entire stores checkpoints as Git refs. The project selects `et` for checkpoint sync and disables automatic session uploads by default. Contributors who do not use Entire need no setup.

## Opt in with Hermes

1. Install the Entire CLI and the [Hermes adapter](https://github.com/entireio/external-agents/tree/main/agents/entire-agent-hermes). Make sure `entire-agent-hermes` is on `PATH` and `HERMES_HOME` points to the intended profile.
2. In your clone, run `git remote -v`. If `et` is absent, use `git remote add et <private-Entire-clone-URL>` with the URL from Entire. Verify both the fetch and push URLs point to the intended private repository. Do not change `origin` or the upstream of `main`.
3. From each worktree where you want to capture Hermes sessions, run:

   ```sh
   entire enable --local --agent hermes --checkpoint-push-remote et --telemetry=false --skip-push-sessions
   entire status --detailed
   entire checkpoint list --outgoing --json
   ```

   Restart a running Hermes gateway after first installing the observer. The Git hooks are shared between worktrees, but the observer registers checkout paths individually.

4. Checkpoints can include prompts and responses. If you want automatic uploads, set `strategy_options.push_sessions` to `true` in `.entire/settings.local.json`, preserving the other keys. Verify `entire status` says checkpoints sync to `et` before pushing. If `et` is missing, checkpoint sync is disabled; a read fallback to `origin` is not an upload destination.

Use `entire session list` to inspect sessions and `entire checkpoint list --outgoing` to inspect pending checkpoints. Pushing code to GitHub does not mirror it to Entire. Push a branch to `et` explicitly when needed, without `-u`, to keep the GitHub upstream.
