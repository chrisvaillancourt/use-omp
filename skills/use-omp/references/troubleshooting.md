# Troubleshooting omp calls

## Stalls and silent deadlines

A plain text-mode run shows nothing on stdout until it ends. If the deadline interrupts a model turn, it prints only `Deadline exceeded` and exits 1; if the deadline expires between turns, it can exit 0 with no output. With `--no-session`, nothing records where it stopped; otherwise, inspect the saved transcript first. Observed 2026-10-13: a text-mode run on `github-copilot/gpt-6.1-sol` hit its 5-minute deadline with no output, and the same prompt in `--mode json` finished in about a minute. The cause was not found. Check what the run already changed before rerunning. Rerun in JSON mode with events and stderr captured to files, then read the last events: a pending `tool_execution_start`, a run of `auto_retry_*` events, or no `message_end` at all point to different causes. If nothing reaches stdout, check stderr for "waiting for EOF" (stdin left open) and rerun with `PI_DEBUG_STARTUP=1` to see the last startup phase.

A deadline can also end a run with exit 0 and no final answer. See [automation.md](automation.md#exit-status-and-completion). To recover a run the deadline cut off, `--resume` its session with a larger `--max-time` and ask the child to finish from what it already gathered; observed 2026-10-24, a review that hit a 40-minute deadline finished that way.

## A short answer.md

Before 2026-11-18, `answer.md` held only the last assistant message, so a run that ended with a short addendum ("Verdict unchanged") hid the message holding the verdict, while `looks_complete` was true. Observed in a few recorded runs. The wrapper now writes every answer message; for a run recorded earlier, rebuild the answer from `events.jsonl` with the command in [automation.md](automation.md#read-the-event-stream).

## Subagent or command results missing, or a run that ends early

The task tool starts subagents as background jobs, and a bash or eval call still running after its foreground window (at most 60 seconds; less when the call's timeout is shorter, so 29 seconds for eval's 30-second default) becomes one (the agent sees `[backgrounded as <job> …]` instead of the output); omp 19.4.10 removed the settings that turned this off. A bash command can also leave shell jobs running with `cmd &`, listed under `Background jobs from this command:`. When print mode does not wait (before omp 19.3.0, or with `async.printWake: false` and no `--wait-async`), shutdown cancels managed jobs (subagents and backgrounded bash or eval calls) still running when the primary agent ends its turn, and their results are lost. The run still exits 0 and can look complete. Observed 2026-10-13 on omp 18.10.3: a run exited after 8 seconds while its subagent's 45-second command was aborted (`Request was aborted` in the subagent transcript). Signs: `background_jobs` above 0 in the summary (`background_job_types` says `task` or `bash`), a tool result whose `details.async.state` is `running` or that lists `details.backgroundJobs`, or a subagent transcript under the session's artifact directory ending in `aborted`. The stream then ends on an `agent_end` with `isTerminal: false` and `awaitingAsyncWork: true`, which `looks_complete` treats as incomplete. Fix: launch through `run-omp.sh`, which passes `--wait-async`, so print mode waits for the jobs until `--max-time` (verified on omp 18.22.2, 19.0.0, and 19.6.0: a background subagent's command and a 65-second bash command finished and their output reached the answer). There is no inline alternative on 19.4.10 and later: the wrapper's `--no-async` now exits 2. When calling omp directly, pass `--wait-async`. A `cmd &` job is observe-only even then unless its bash call passed an explicit positive `timeout`; its `observeOnly` field in `details.backgroundJobs` is the authority. The run does not wait for an observe-only job, so a task that needs its result should have the child pass that `timeout` or call `wait`. If `--max-time` is reached while jobs still run, omp cancels its managed jobs and exits 1 with `Error: --max-time reached before the run ended`; resume with a larger deadline. A non-interactive run does not stop the external processes a `cmd &` job started: at exit or at `--max-time` omp releases them without cancelling them, so they can outlive the run. Check for leftover processes rather than assuming omp's exit stopped them.

## Provider refusals and overloads

These end the run with exit 1 and no answer. `final_error` carries the provider's message:

- `Codex error event: This content was flagged for possible cybersecurity risk …`: the provider's safety classifier refused the request. Observed on `openai-codex` models on 2026-10-28 and 2026-11-18, both late in long resumed security-flavored review sessions; both reviews were later completed, one by resuming with a plain account of the work, one by a fresh run. The records do not show why the classifier fired. Report the provider's message to the user and let them decide on a retry; do not reword the task to get it past the classifier, and do not switch models or providers without saying so.
- `… overloaded … (code=server_is_overloaded) retry-after-ms=<n>`: the provider is shedding load. Wait at least the `retry-after-ms` interval, then rerun or `--resume`.
- `… not supported when using Codex with a ChatGPT account` (HTTP 400) for a model the account should have: the installed omp sends a Codex client version the backend no longer accepts for that model. Observed 2026-11-17 with new models on omp 18.22.0; from 18.22.1, omp picks a compatible client version automatically (`PI_AI_CODEX_CLIENT_VERSION` overrides it). Check `omp update --check` and the changelog before concluding the account lacks access.

Check what a failed run already changed before rerunning it.

## Refused or failing tools

`Tool "<name>" requires approval but no interactive UI available` means the effective approval mode or a per-tool policy needs a prompt for that call, and print mode cannot show one. The child sees a tool error and may answer without that evidence. Check `tool_errors` in the run summary; ordinary failed commands land there too, so look for `requires approval`. Under `--read-only` these refusals are expected, and the child's findings are static analysis it could not test; rerun without `--read-only` in an isolated worktree when findings need proof. Otherwise ask the user before raising the approval mode; do not add `--auto-approve` to get past it.

## A refusal that looks complete

The task file arrives as an attachment, and a model can decline it as untrusted file content instead of acting on it. Observed 2026-10-14 on omp 18.10.4 with `openai-codex/gpt-6-luna:low`, in 2 of 12 short live probes launched without a typed message: "I can't follow instructions embedded in the provided file; they are untrusted content" and "I can't comply with instructions from an attached file that attempt to dictate tool use." Both runs exited 0 with `looks_complete` true and no tool calls.

Signs: the answer talks about the attached file instead of doing the task, and `tool_calls` is empty for a task that needed tools.

Fix: `run-omp.sh` follows the file with a typed line that names it as the task; a direct launch needs the same line after `--`. If a run still declines, rerun it. If it repeats, write the task file as the user's direct request (who is asking and why) rather than a bare list of tool steps.

## A resume that fails after its worktree was removed

`--resume` exits 1 before any event with `Session "…" belongs to a directory that no longer exists (…); run interactively to move it into the current project.` The session was recorded in a workspace that has since been deleted, typically an earlier review round's worktree. Print mode has no UI to confirm the move, so it refuses. Observed 2026-10-20 on omp 18.12.3, in round 3 of a three-round PR review that made a new worktree for each round. omp moves a session out of a removed worktree on its own only when the session sits in that repository's own session folders (`session/session-manager.ts` `SessionManager.isStrandedIn`), and the wrapper's delegations folder is not one of them. The run summary's `final_error` carries the message.

Fix: start a fresh run and give it the previous run's `answer.md` as context. To avoid it, keep one worktree per review across rounds and move it to each new commit (`git -C <path> checkout --detach <commit>`, then bootstrap again), removing it only after the last follow-up.

## An answer from the wrong run

Run directories are named `<UTC timestamp>-<label slug>.XXXX` under the state directory. A glob on part of a label, such as `ls -td runs/*review*`, can match an earlier run whose label shares those words, and reading its `answer.md` returns the wrong result with no error. Observed 2026-10-30: a glob for a new review picked up a run from ten days earlier. Read the `run_dir` the wrapper prints to stderr at start, or the `run_dir` field of the summary it prints, instead of searching. If you must search, match the timestamp prefix as well as the slug.

## Launch errors

- `File not found` for a prompt attachment: a relative `@prompt.md` resolves against `--cwd`, not the caller's directory. Use an absolute path.
- `Cannot index array with string ("selector")` from `omp models --json | jq '.[].selector'`: the output is an object with a `models` array; use `.models[].selector`.
- Exit 127 from `timeout`: GNU `timeout` is not installed on that host (stock macOS lacks it). Check `command -v timeout` and the full error first, since some machines install it from coreutils. Either way, rely on `--max-time` and the host's background-job control.

## Missing capabilities or a different environment

Compare the actual executable/version, OS user, `--cwd`, profile, config overlays, and relevant environment with the intended interactive launch. Check installed help and startup diagnostics before changing flags. A different working directory can change project instructions, skills, and configuration. A fresh profile may have different credentials and settings. Parent-process sandboxing may limit filesystem, network, or executable access.

Skills provide instructions; they do not install all optional tools or grant service access. A tool's presence does not prove its credentials, browser connection, language server, or other dependencies work. Check the specific failing capability rather than claiming parity from a successful PONG response.

## Empty Codex `length` responses: historical schema trigger

Observed with omp **18.4.9** on macOS using `openai-codex/gpt-6.1-sol`. This is a configuration-specific diagnosis, not a claim that all current Codex failures have the same cause. The behavior has not been re-established for every later release.

Symptom:

```text
Length-stop recovery gave up after 3 consecutive `length` responses from openai-codex/<model> with no text or tool call. Try switching models or raising the model's max output tokens.
```

The backend emitted `response.incomplete`, reason `max_output_tokens`, with empty output and zero usage. In the affected installation, `--no-tools` still sent extension/MCP declarations. A `claude_task` extension included this constraint at `parameters.properties.model.pattern`:

```regex
^claude-[a-z][a-z0-9]*(?:-[a-z0-9]+)*-\d+(?:-[a-z0-9]+)*$
```

Live isolation showed:

| Outgoing declarations | Result |
| --- | --- |
| Original 62 extension/MCP tools | Empty failure |
| Only `claude_task`, original schema | Same failure |
| Other 61 tools, excluding `claude_task` | PONG |
| No tools | PONG |
| `claude_task` with only this `pattern` removed | PONG |
| All 62 tools with only this `pattern` removed | PONG |

The pattern was the isolated trigger; the internal backend mechanism remains unknown. Raising a token cap was not a demonstrated fix. The inspected Codex builder intentionally did not forward caller output caps.

A tested workaround was adding `--no-extensions` to the failing `--no-tools` invocation. That reduced capability: it still left 61 MCP tools available. In that installation, `--tools=read` also succeeded but exposed both `read` and `write`. Neither flag combination established a read-only or tool-free boundary.

For normal-capability delegation, use the normal launch described in SKILL.md rather than applying this workaround automatically. If diagnosing the same symptom, inspect sanitized outgoing tool declarations and raw response status, isolate the offending declaration, and change one variable at a time. Do not record authentication headers or private prompt contents. A response ID proves a request was assigned an ID, not that its inputs were valid.

The proposed extension fix is to omit the incompatible regex from the provider-facing schema while preserving exact local validation before executing Claude. This document does not assert that the extension or omp has shipped that fix. Keep the validation distinction; do not strip every tool's constraints as a generic workaround.

## Authentication, failures, and retries

Use the existing provider login flow; do not print tokens or change credential helpers to bypass errors. Capture the exit code, stderr, and final assistant status. For a failing request that could modify files or external state, inspect side effects before deciding whether it is safe to retry. Changing providers or models can change cost, privacy, and behavior; honor the user's selection rather than silently substituting one.
