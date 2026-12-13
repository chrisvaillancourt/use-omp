# Maintaining use-omp

## After editing the skill or upgrading omp

1. Run the tests. After a skill edit, the free tier is usually enough. After an omp upgrade, run the live tier, which runs the free tier first:

   ```sh
   scripts/test-offline.sh                              # free, about 10 seconds
   scripts/verify-skill.sh openai-codex/gpt-6-luna:low  # six live calls, a few cents
   scripts/verify-skill.sh --probe bash openai-codex/gpt-6-luna:low  # one probe, to rerun a SKIP
   ```

   The live tier records into a throwaway directory, not your ledger or `omp stats`. Every check prints PASS, FAIL, or SKIP. A SKIP means the model never made the tool call a probe needed; rerun that probe alone with `--probe NAME` (`resume` also runs `normal`). A FAIL that says the model declined the task as an attached file's instructions means the typed task line stopped working (see [decision 12](decisions.md#12-a-typed-line-names-the-task-file-as-the-users-request)). Artifacts stay in the printed work directory.
2. A failed version check alone means omp changed. Read the changelog for print mode, events, sessions, approval, task, and async. A package install has it at `"$(dirname "$(realpath "$(command -v omp)")")/../CHANGELOG.md"`. A compiled binary (`file "$(command -v omp)"` says Mach-O or ELF) has no changelog or source beside it: run `npm pack @oh-my-pi/pi-coding-agent@<version>` in an empty scratch directory and extract it, which gives the release's `CHANGELOG.md` and `src/`. Diffing the old and new `src/` shows what changed. Re-verify the affected claims. Then update the version in SKILL.md ("last verified against omp **x.y.z**") and in the README.
3. Any other FAIL means a documented behavior drifted. Fix the skill text, the scripts, or both, and record the change in [decisions.md](decisions.md) if it changes a decision.
4. Reinstall the skill. Installed copies don't follow this checkout:

   ```sh
   pnpm dlx skills add . --skill use-omp --agent claude-code --global --yes   # or chrisvaillancourt/use-omp once pushed
   ```

   Start a new Claude Code session to pick it up.

## Adding or changing tests

- Add a test only for behavior the skill documents or the scripts implement. The README's Verification section lists what each tier covers.
- Keep live probes isolated: they run with memory off (the wrapper's default) and throwaway record directories, so they neither read the user's memory or ledger nor add to them. Don't pass `--memory` in a probe.
- Prefer the free tier. Use a fixture for event-parsing behavior, the stub `omp` for wrapper behavior, and a no-prompt CLI call for omp facts. Add a live call only when the behavior depends on what omp does during a model run.
- The declined-task pattern lives in `tests/fixtures/declined-task.ere`, one extended regular expression per line. When a model declines a task in a new way, add its answer as `tests/fixtures/answers/declined-*.md`; add answers that must stay SKIP as `skip-*.md`.
- Build event fixtures from a real run's `events.jsonl`. The wrapper already drops `message_update`, `tool_execution_update`, and `tool_stream_update` records; drop them from older runs too, strip signature or encrypted fields, and replace local paths with neutral ones such as `/work` and `/tmp`. Then confirm that the summary is unchanged.
- To check that a new test can fail, break the code it guards in a copy of the working tree (`rsync -a --exclude .git ./ <scratch>/`) and confirm the test fails there.

## Where the records are

| What | Default location | Override |
|---|---|---|
| omp transcripts of delegated runs | `~/.omp/agent/sessions/--agent-delegations--/` | `USE_OMP_SESSION_DIR` |
| Run directories (prompt, events, stderr, exit, summary, answer) | `~/.local/state/use-omp/runs/` | `USE_OMP_STATE_DIR` |
| Ledger, one JSON line per run | `~/.local/state/use-omp/runs.jsonl` | `USE_OMP_STATE_DIR` |

Read the metrics:

```sh
skills/use-omp/scripts/report.sh [--since YYYY-MM-DD] [--json]
omp stats --summary          # or `omp stats` for the dashboard; see the /agent-delegations/ folder
```

`report.sh` covers delegation outcomes: completion rate, nonzero exits, approval refusals outside `--read-only`, runs with tool errors (informational), subagent failures, duration, and estimated primary plus inline-subagent cost. `omp stats` covers tokens, latency, error rate, and total cost, including background subagents and the advisor.

Retention is manual. Since 2026-10-21 the wrapper drops progress-only events from each run's `events.jsonl`. To shrink run directories recorded before that, rewrite each file the same way, when no delegation is running (omp would keep writing to the replaced file):

```sh
state=${USE_OMP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/use-omp}
for f in "$state"/runs/*/events.jsonl; do
  LC_ALL=C grep -v -E '^\{"type":"(message_update|tool_execution_update|tool_stream_update)"' "$f" > "$f.tmp"
  if [ $? -le 1 ]; then mv "$f.tmp" "$f"; else rm -f "$f.tmp"; fi
done
```

Delete old run directories when you no longer need them; `omp gc --archive` archives cold transcripts, which can leave older ledger `session_file` paths stale. `omp gc --compress` (omp 18.10.4 and later, APFS or NTFS) compresses idle transcripts in place and keeps those paths valid; on 18.10.4 it can exit 1 when a session holds a pretty-printed JSON artifact over 1 MiB ([can1357/oh-my-pi#15745](https://github.com/can1357/oh-my-pi/issues/15745)). Records hold prompts, source code, and tool output, so keep them private.

## Re-auditing usage

The ledger answers most questions directly. For runs launched without the wrapper, or to study how agents used the skill:

- Search Claude Code transcripts (`~/.claude/projects/*/*.jsonl`) for `"skill":"use-omp"`, `<command-name>/use-omp<`, `omp -p`, and `run-omp.sh`. Each ledger line's `caller.claude_session_id` links a run to its Claude session.
- Look for runs without `--mode json`, `--no-session` launches, retries after failures, the user correcting a model or provider, failed resumes, and refused launches. In the ledger, compare `model_requested` with `model` to see how bare IDs and defaults resolved.
- Repeat the cold-start test from the [audit](2026-10-13-audit.md#method): give a fresh agent only SKILL.md and a realistic task, with `USE_OMP_STATE_DIR` and `USE_OMP_SESSION_DIR` pointed at a scratch directory, and ask for a friction log.

## Known limits

- `looks_complete` is a heuristic. It cannot tell whether the answer is right, or whether the child declined the task; check the evidence.
- `write_targets` misses files changed through `bash`, and an `edit` input in a format it does not parse (it reads sloppy `@@:open`, hashline, and apply_patch headers) reports `?`. `git status` is the authority.
- `background_jobs` is an upper bound in one case: a task call that mixes blocking and background agents can return after some of its background agents have finished, and the summary counts every ID in `details.async.jobIds` while the batch's state is `running` (omp 19.6.0 `src/task/index.ts:730-741`, `1366-1383`). The per-agent statuses are in `details.progress`, which the summary does not read.
- With a direct launch that has no `--wait-async` under a user config with `async.printWake: false`, background subagents are cancelled at exit, and slow bash or eval calls stay in the foreground instead of moving to the background; without `--wait-async`, `cmd &` shell jobs are never waited for. The wrapper passes `--wait-async`, so they finish, up to `--max-time`, except a `cmd &` job whose bash call set no explicit positive `timeout`, which stays observe-only (its `observeOnly` field says so). The external processes of a `cmd &` job are released, not stopped, when a non-interactive run ends. omp 19.4.10 removed the settings that ran these jobs inline, so the wrapper's `--no-async` exits 2. Background subagent spend is not in the summary, and `subagent_failures` sees only inline subagents.
- `answer.md` joins every answer message (a normal `stop` with no tool call left). A child that answers, then adds a long unrelated message, puts both in the file; `answer_messages` in the summary says how many there are.
- The wrapper depends on the `--wait-async` flag and the setting IDs `async.printWake` and `memory.backend`, and bare-ID resolution on `modelProviderOrder`, `modelRoles`, and the `id` field of `omp models --json`. The offline tests fail if omp renames any of them, and the live tier's subagent and 65-second bash probes check that background jobs still finish and reach the answer.
- Every bash command, inline or in the background, runs under omp's tool timeout (300 seconds by default, capped by `tools.maxTimeout`). Tasks with longer commands should tell the child to pass a larger `timeout` to bash.
- The wrapper cannot forward INT when it was started as a background job; cancel with TERM.
- omp's logs do not list the loaded skills, tools, or extensions. To check a capability, ask the child and confirm with a tool call in the events.
- The skill was verified on macOS with zsh and bash 3.2 tooling. The scripts avoid GNU-only flags, but Linux has not been exercised.
- omp flags passed after `--` are checked against the wrapper's owned list token by token, values included, so a value that looks like an owned flag is refused ([decision 19](decisions.md#19-other-omp-flags-pass-through-after----the-wrapper-refuses-only-the-ones-it-owns)).

## Open follow-ups

Known tech debt, each with its disposition and what should trigger the work. Add a row when you defer something, and delete it when it is done (record the outcome in the commit, or in the decision or audit it touches). The [audit's follow-ups](2026-10-13-audit.md#follow-ups) keep the history of earlier items.

| Item | Disposition | Trigger |
|---|---|---|
| `check_exit_predicate` in `scripts/verify-skill.sh` derives the expected exit from `final_stop_reason` alone. A run whose length-stop recovery gives up exits 1 while its last `message_end` still says `length`, so the check would fail a correctly incomplete run. | **Defer** | A probe or a real run reaches that case; then also accept exit 1 when `final_stop_reason` is `length`. |
| The pass-through denylist refuses a flag value that looks like an owned flag (`-- --append-system-prompt -p`). | **Defer** | Someone needs such a value. Fix by skipping the token after an omp flag that takes a value, from a list generated from `omp --help` (`--flag=<value>`), and add an offline check. |
| Exit 2 means either a wrapper usage error or a flag omp rejected after `--`. | **Defer** | A caller needs to tell them apart without reading `final_error`. Option: write no run record for wrapper usage errors (already true) and document that a recorded run with exit 2 is omp's. |
| A separate review workflow keeps its own copy of the omp launch, without the completion checks and with `--no-session`. | **Defer**, owned by that workflow | Next change to that workflow: switch it to `run-omp.sh`. |
| ShellCheck reports 17 SC1007 warnings (`var= value` empty assignments and `CDPATH= cd`) and 4 SC2034 warnings (variables used only inside `check` eval strings). All are false positives. | **Skip** unless ShellCheck is added to the free tier | Adding ShellCheck to `scripts/test-offline.sh`: then write `var=''` and add `# shellcheck disable=SC2034` where needed, so real warnings stand out. |
| A local branch, `skill-defaults-and-publish`, has no commits beyond `main`. | **Do** when convenient (local only, never pushed) | Next local cleanup: `git branch -d skill-defaults-and-publish`. |
