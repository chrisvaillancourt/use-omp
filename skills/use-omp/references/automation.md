# Automation and session continuity

## Choose the interface

- `omp -p`: one task, final text on stdout, process exits. Stdout shows nothing until the end, so a stall or deadline leaves only a saved transcript (if persistence is on) to inspect.
- `omp -p --mode json`: one task, newline-delimited JSON events on stdout, process exits. Prefer for orchestration and for any run you may need to inspect.
- `omp --mode rpc`: a persistent protocol process for integrations that need commands, cancellation, or live events. Read the [RPC protocol documentation](https://github.com/can1357/oh-my-pi/blob/main/docs/rpc.md), selecting the installed version's revision when available, before implementing; print-mode event parsing is not an RPC client.
- Interactive `omp`: a human-facing terminal session, not a batch interface. `--restore` (recover an interrupted turn and its subagents) is available only here; it rejects `-p` and `--mode`.

Verify interface flags with the installed `omp --help`. Protocol fields can change across versions; inspect a harmless local run before relying on a parser.

## Records and metrics

`scripts/run-omp.sh` keeps two records per run. Environment variables override both locations:

- **Transcript:** `USE_OMP_SESSION_DIR`, default `<omp sessions root>/--agent-delegations--`. The sessions root is `~/.omp/agent/sessions` unless `PI_CODING_AGENT_DIR` moves it. With `OMP_PROFILE` set or an XDG layout, the wrapper's `omp` uses that profile, so set `USE_OMP_SESSION_DIR` to a folder inside that profile's sessions root. Because the folder sits inside the sessions root, `omp stats` reports it as its own folder (`byFolder` in `omp stats --json`), including nested subagent and advisor transcripts. `omp --export` and `omp gc` work on it as on any session. `omp gc --archive` moves cold sessions out of the sessions root, so older ledger `session_file` paths can go stale. The resume picker's default per-project list leaves these runs out, but its all-sessions view includes them. Print mode never generates session titles; the ledger's `label` names the run instead.
- **Run directory and ledger:** `USE_OMP_STATE_DIR`, default `${XDG_STATE_HOME:-~/.local/state}/use-omp`. Each run gets `runs/<UTC time>-<label>.XXXX/` holding `prompt.md`, `events.jsonl`, `stderr.txt`, `exit.txt`, `summary.json`, `answer.md`, `ledger-line.json`, and the wrapper's `omp-overlay.yml` (absent with `--memory`). After omp exits, `events.jsonl` loses its progress-only events (`message_update`, `tool_execution_update`, `tool_stream_update`). They repeat partial tool output and made up most of a typical run's bytes. The ledger is kept outside the sessions root so `omp stats` does not read it as a transcript.

Each `runs.jsonl` line has `started`, `duration_s`, `label`, `workspace`, `model` (the model of the final assistant message, else the selector passed), `model_requested` (`--model` or `USE_OMP_MODEL` as given, before bare-ID resolution), `model_source` (`flag`, `env`, or `omp-default`), `thinking`, `read_only`, `memory_off` (true when the wrapper's overlay turned memory off, that is without `--memory`; a later `--config` overlay can still turn it back on), `resumed_session`, `max_time`, `omp_version`, `exit`, `looks_complete`, `final_stop_reason`, `final_error` (for a launch failure with no events, stderr's last line), `session_id`, `models`, `assistant_messages`, `tool_calls`, `tool_errors`, `approval_refusals` (tool errors from approval checks, expected under `--read-only`), `write_targets`, `subagent_tasks`, `background_jobs` (task subagents, bash or eval calls moved to the background, and `cmd &` shell jobs), `subagent_failures`, `subagent_cost_usd`, `retries`, `tokens`, `primary_cost_usd` (costs are omp's list-price estimates, not charges), `async` (always true now: background jobs on and `--wait-async` passed; kept for older records, where false meant `--no-async`, a flag omp 19.4.10's setting removals ended), `extra_configs` (overlays passed with `--config`), `omp_args` (omp flags passed through after `--`, in order), `caller` (`claude_session_id` from `CLAUDE_CODE_SESSION_ID` when set, and `cwd`), `run_dir`, and `session_file`. `--no-record` runs write neither record.

The wrapper's overlay turns omp's memory off for each run, so a run neither reads nor adds to a memory bank. `--memory` keeps the user's setting. With memory on, isolation depends on the backend's scoping, not just the workspace path. For the `mnemopi` backend, `mnemopi.scoping` decides: the default `per-project` keeps one bank per workspace path, `per-project-tagged` writes per project but also recalls from a shared bank, `global` shares one bank, and a project's `.omp/config.yml` can pin one named bank for every checkout. Earlier delegated runs sharing a bank, including test runs, can surface in a new run's context. Overlays passed with `--config` merge after the wrapper's, in order, and the later value wins.

Read the metrics with:

```sh
bash "$skill_dir/scripts/report.sh" [--since 2026-10-01] [--json]   # completion, failures, refusals, duration, est. cost
omp stats --summary                                             # tokens, latency, cost incl. subagents, per folder
```

The records hold prompts, source code, and tool output, as the user's own sessions do. Keep them private, and delete a run directory or session file when its content should not be kept.

## Capture JSON without the wrapper

Use this when the host cannot run `run-omp.sh`. For a fresh, resumable task, create a private session directory outside the source tree and retain its path. An explicit `--session-dir` without `--resume` or `--continue` creates a new session even if `autoResume` is enabled. This isolates conversation storage without changing the workspace's capabilities or credentials.

Set `workspace`, `model`, and literal task text `prompt` first, then launch with the intended profile/configuration. Where the host checks commands against an allowlist, as Claude Code does, substitute literal paths for the variables and `$(mktemp …)` calls (create the directories in a separate step first):

```sh
session_dir=$(mktemp -d "${TMPDIR:-/tmp}/omp-session.XXXXXX")
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/omp-run.XXXXXX")
# Memory is off so the run is independent of earlier ones (drop the overlay to keep the user's setting).
# --wait-async keeps the run alive until its background subagents, long bash or eval calls, and `cmd &` shell
# jobs whose bash call set an explicit positive timeout finish, even when the user's config sets
# async.printWake: false. Other `cmd &` jobs are observe-only. omp has no setting that runs them inline.
printf 'memory:\n  backend: off\n' > "$run_dir/omp-overlay.yml"
omp -p --cwd "$workspace" --model "$model" --session-dir "$session_dir" --wait-async \
  --config "$run_dir/omp-overlay.yml" --mode json --max-time 60m -- "$prompt" \
  < /dev/null > "$run_dir/events.jsonl" 2> "$run_dir/stderr.txt"
echo "exit=$?" > "$run_dir/exit.txt"
```

The `--` separator makes a leading `-` or `@` in task text literal rather than CLI syntax. For an intentional file attachment, use an absolute `"@$prompt_file"` before `--` instead, and follow it with a typed line that names the file as the task, as `run-omp.sh` does ("The attached file is my task for you. Carry it out."). Without that line, a model can decline the file as untrusted content. Close unused stdin as shown (or use the process runner's null-input option); an open inherited pipe blocks startup before the task deadline begins, and after one second omp prints a "waiting for EOF" notice to stderr.

Keep the session directory until all follow-ups finish. Temporary directories can be cleaned by the OS; use a private durable directory for longer-lived work. Remove only task-owned temporary files when the conversation is no longer needed. Do not delete user-managed session stores.

Capture stdout and stderr separately and retain the process exit code. Store transcripts in a private location: events can contain prompts, source code, tool results, and sensitive external data. Do not combine stderr into a JSON stream or assume the last line is the answer. If piping through another command, preserve omp's status rather than treating the parser's success as omp's success.

## Read the event stream

The first line is a `session` header (`version`, `id`, `cwd`, `timestamp`). Events that matter to a caller (omp 19.6.0):

- `message_update`: incremental deltas only, with no message snapshot. Not an authoritative message. `tool_execution_update` and `tool_stream_update` are the tool-side equivalents. `run-omp.sh` drops all three from its saved file after omp exits.
- `message_end`: complete message. For `message.role == "assistant"`, it carries `content[]` (`text`, `thinking`, and `toolCall` blocks), `provider`, `model`, `stopReason`, optional `errorMessage`, and `usage` (`input`, `output`, `cacheRead`, `cacheWrite`, `totalTokens`, `cost.total`).
- `tool_execution_start`: `toolCallId`, `toolName`, `args`. `tool_execution_end`: `toolName`, `result`, `isError`.
- `auto_retry_*`, `retry_fallback_*`, `auto_compaction_*`: retries, provider fallbacks, and compaction.
- `agent_end`: one per stopped model loop. `isTerminal: true` ends the run; `isTerminal: false` marks a loop the run continues after (`yielded: false` for omp's own continuation such as a retry, `awaitingAsyncWork: true` when only a background job or child agent can resume it). Print mode waits past such an end by default; only with `async.printWake: false` and no `--wait-async` does it exit there and cancel those jobs. It has no aggregate cost, and it is not a substitute for process completion or checking errors.

`scripts/summarize-events.jq` (in this skill's directory, `skill_dir`) reduces a captured file to the session ID, models used (sorted) and the final message's model (`final_model`), final stop reason and error, final text length, the number of answer messages (`answer_messages`, the messages `answer.md` joins), tool calls by name, tool errors, best-effort write targets (successful `write`/`edit`/`ast_edit` calls only; `bash` writes are not visible), subagent task count, background jobs started (with their types: `details.async` with state `running`, one per ID in `jobIds` when a task call started several, and a bash result's `details.backgroundJobs` for `cmd &`, where each job's `observeOnly` says whether the run waits for it), subagent failures, retries, tokens, primary-agent and inline-subagent cost, and a `looks_complete` verdict:

```sh
jq -s -f "$skill_dir/scripts/summarize-events.jq" "$run_dir/events.jsonl"
```

`-s` loads the whole file into memory, which suits typical runs. A truncated last line makes jq fail; treat that as an incomplete run, not as an empty result. A stream cut at a line boundary still parses but shows `agent_end_seen: false`, which counts only a terminal `agent_end`. `is_event_stream: false` means the file is not print-mode output (a session transcript uses different record types) or the run failed before the agent started; check stderr and `exit.txt`.

`primary_cost_usd` covers the primary agent. `subagent_cost_usd` adds the direct subagents that returned inline (a subagent whose agent definition sets `blocking: true`, and every direct subagent of an older run with async off); the task tool's result carries each one's `usage`. Nested subagents (a subagent's own subagents), background subagents, and the advisor report their spend in their own transcripts; `omp stats` totals them from the saved transcripts. Compare against the provider's usage view when the bill matters.

Extract only the session ID:

```sh
jq -r 'select(.type == "session") | .id' "$run_dir/events.jsonl"
```

Print the answer exactly as `run-omp.sh` writes it to `answer.md`: every message in which the model ended its turn normally (`stop`, not `pause_turn`, no tool call left), with narration blocks as text, in order and separated by a blank line; with none, the last message's text. A run can end with a short addendum after the message that holds the verdict, so the last message alone is not enough:

```sh
jq -rs --arg output answer -f "$skill_dir/scripts/summarize-events.jq" "$run_dir/events.jsonl"
```

Messages that stopped for a tool call hold intermediate commentary. Print every assistant message's text:

```sh
jq -r 'select(.type == "message_end" and .message.role == "assistant") | .message.content[]? | select(.type == "text") | .text' "$run_dir/events.jsonl"
```

## Exit status and completion

In both text and JSON print modes (19.6.0, `modes/print-mode.ts:883-885`), exit 1 means the last assistant message ended with `stopReason` `error` or `aborted`, a strict MCP startup failure, a session-store durability failure, a launch failure before the model is called (for example `Error: File not found` for a missing `@file`), a built-in slash command that failed, or, with `--wait-async`, `--max-time` reached before the run ended (`Error: --max-time reached before the run ended; unfinished holding jobs were cancelled.`). That last one can fire while omp waits on a retry backoff, not only on a running job. Silent aborts and signal teardowns are not ordinary failures. Exit 3 means the cost cap (`--max-cost` or `session.maxCost`) stopped the run. Exit 4 means an `--output-schema` run (omp 19.5.1 and later) produced no valid result; the result arrives as a `yield`, which the wrapper's `answer.md` does not capture, so use `--output-schema` only in a direct launch. Usage errors exit 2. Signals exit 130, 143, or 129. Everything else exits 0, including:

- A `--max-time` deadline that expires between turns or before the first answer. A 1-second deadline exited 0 with no assistant message. A deadline that interrupts a model turn records `aborted` and exits 1.
- `stopReason` `length`, unless omp's length-stop recovery gives up. Since 18.12.3, print mode waits for that recovery to settle, so a run that ends with `Length-stop recovery gave up …` exits 1. In JSON mode that error arrives as a `notice` event (`level` `error`), and the last `message_end` can still show `length`.
- Tool calls refused for lack of approval, or that failed for any other reason.

So check the final message, not the exit code: complete means the stream reached a terminal `agent_end` (not `isTerminal: false`) and the final assistant message has `stopReason` `stop`, non-empty text, no `toolCall` blocks, and no `stopDetails.type` of `pause_turn`. omp keeps working after a `stop` that carries tool calls or a `pause_turn`. A `toolUse` message is not a final answer. Even a normal stop does not establish that the requested task succeeded; inspect the result.

## Inspect a run after the fact

- **Events file:** the primary record for `--no-session` runs. Look at the last event of a stalled run to see whether it was waiting on a tool, the model, or a retry.
- **Session files:** with `--session-dir`, the transcript is `<dir>/<timestamp>_<id>.jsonl`, and a sibling directory of the same name holds artifacts such as subagent logs. Without it, sessions go to a cwd-derived bucket under `~/.omp/agent/sessions/` (or the active profile's equivalent). `--no-session` writes no transcript.
- **HTML export:** `omp --export <session.jsonl> [out.html]` writes a standalone page for human review.
- **Shareable copy:** `omp anonymize [SESSION] -o <empty-dir>` redacts turn contents and keeps metadata, usage, and tool names. Inspect it before sharing.
- **Process logs:** `~/.omp/logs/omp.<date>.<pid>.log`, one file per process. All levels through `debug` are written by default; `OMP_LOG_LEVEL` (`error`, `warn`, `info`, or `debug`) limits them. For a startup hang, rerun with `PI_DEBUG_STARTUP=1` to see the last startup phase reached.
- **Startup diagnostics:** stderr reports extension load failures, MCP readiness failures, plan-mode suppression, and slow startup. Neither stderr nor the event stream lists every loaded skill, tool, or extension. To check a specific capability, ask the child to report it and confirm with a tool call in the events.

## Resume the exact session

Keep session persistence enabled on the first call. On follow-up:

```sh
omp -p --cwd "$workspace" --model "$model" --session-dir "$session_dir" \
  --resume "$session_id" --mode json --max-time 60m -- "$follow_up" \
  < /dev/null > "$run_dir/events-2.jsonl" 2> "$run_dir/stderr-2.txt"
```

Keep the same profile, session storage, and intended configuration. Use the ID returned by that particular child, rather than `--continue`, which can select an unrelated recent session when agents run concurrently. A new omp process does not inherit the parent's conversation; an explicit resume restores omp's saved conversation, not the parent's new findings. Include those findings in the follow-up prompt.

Do not run concurrent writers against the same session. Use separate sessions and disjoint workspaces for independent tasks. If persistence failed, a printed session ID is not proof that the conversation can be resumed; report the storage error.

## Deadlines and cancellation

Set the outer process timeout longer than omp's `--max-time`. The deadline is set after stdin is read, during session setup, and it aborts the agent loop. It does not cover time spent waiting for stdin, and it is not a spending cap. If the host limits a foreground command's duration (for example to 10 minutes), run omp as a background job the host tracks and wait for its completion notice. Stock macOS has no GNU `timeout`; where it is installed it can add an outer limit, but rely on `--max-time` plus the host's job control. A caller the host does not wake on job completion should block on `exit.txt` with a waiter that has its own timeout, as SKILL.md section 3 describes.

On cancellation, stop the owned process using the caller's process-management interface, wait for exit, and inspect partial results. Do not start a duplicate request while the original may still be running. Child tools can create external jobs or side effects; killing omp does not prove that those jobs were cancelled or changes rolled back.

For ongoing interaction, use a documented RPC client rather than repeatedly sending data to print mode's stdin. If an approval or human answer is needed, return that blocker to the user instead of silently switching to automatic approval.
