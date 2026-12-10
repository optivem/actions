# Actions repo — Claude Code conventions

## Agent plan files

Agents in `.claude/agents/` write plan/report files to `plans/<YYYYMMDD-HHMMSS>-<suffix>.md`.

- **Filename suffix is agent-specific**, to prevent collisions between parallel runs:
  - `actions-auditor` → `*-audit-actions.md`
  - `actions-auditor-reviewer` → `*-review-actions-auditor.md`
  - `actions-auditor-consistency` → `*-audit-auditor-reviewer-consistency.md`
- **Timestamp source.** All agents use `date -u +%Y%m%d-%H%M%S` for the UTC prefix.
- **Lifecycle.** Items are removed from the plan file as they are executed, the file is deleted when empty, and the `plans/` directory is deleted when it contains no files.
- **Do not silently clobber.** Before writing, check `plans/` for an existing file with the same suffix. If one exists with open unchecked items, do NOT overwrite — write to a new distinct timestamp and surface the coexistence to the author.

## `check-*` actions must not swallow errors

A probe's boolean output (`exist`, `exists`, `results[i].exists`, etc.) must reflect a definitive answer to the question the action name asks:

- `true` only when the resource demonstrably exists (e.g. HTTP 200, tag matches).
- `false` only when the resource demonstrably does not exist (e.g. HTTP 404, clean response with no match).

Anything else (401/403, unexpected HTTP code, 5xx after retries, network failure, malformed response, token-exchange failure) is not a definitive answer. The probe fails hard (`echo "::error::..."; exit 1`) with a specific message naming the resource and the likely fix. Returning `false` on an indeterminate result hides the real cause and turns misconfiguration into a silent skip (e.g. a 403 from GHCR coerced to `exists=false` skips the acceptance stage, and QA then fails looking for an RC tag that was never published).

`fail-on-error` inputs on `check-*` actions are vestigial under this rule (the loud behaviour is mandatory); remove them when the action is next touched.

## README updates

For an input-only change to one action, edit the README directly. Run the `actions-readme-updater` agent only when an action is added, removed or renamed: it reads every `action.yml` and costs about 60-100k tokens per run.

## Verification gate

What a change must pass before its commit (the same checks CI runs on push, `.github/workflows/commit-stage.yml`, `test-actions.yml`, `lint-shell-policy.yml`, `lint-gh-usage.yml`):

- Every `action.yml` parses: `fail=0; for f in */action.yml; do yq eval '.' "$f" > /dev/null || fail=1; done; [ "$fail" = 0 ]` (mikefarah `yq`, as in the *Parse every action manifest* step of `commit-stage.yml`; a malformed manifest fails it).
- Shell scripts: `bash shared/_lint/check-shell-scripts.sh` (`bash -n` and shellcheck), `bash shared/_lint/check-no-inline-run.sh`, `bash shared/_lint/check-no-pwsh.sh` and `bash shared/_lint/check-no-raw-gh.sh`.
- Workflow files, when changed: `actionlint`.
- The tests of each changed action: its `test.sh` or `_test-*.sh` (the list is in `.github/workflows/test-actions.yml`); a new test is added there too.

A check whose tool is missing locally (`yq`, `shellcheck`, `actionlint`) is left to CI and named as not run locally, never counted as passed.
