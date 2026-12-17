# Design decisions

Each entry records what was decided, why, the evidence, and when to revisit it. Evidence and experiments are described in [the 2026-10-13 audit](2026-10-13-audit.md). Behavior claims were verified against omp 18.10.3 unless noted, and rechecked against the 18.10.4 and 18.12.3 source diffs, the 18.22.2, 19.0.0, and 19.6.0 sources, and live tiers.

## 1. JSON event mode is the default launch

**Decision:** Every launch uses `omp -p --mode json`, with events, stderr, and the exit code captured to files. Plain text mode is not recommended even for one-off calls.

**Why:** Text mode prints only the final message. When a run stalls or hits its deadline, nothing records where it stopped. Usage showed a text-mode run that hit a 5-minute deadline with no output, while the same prompt in JSON mode finished in about a minute. The event stream also records each tool call, the model that answered, stop reasons, and token cost, which the summary and ledger build on.

**Revisit if:** omp changes its event schema. `scripts/verify-skill.sh` and `summarize-events.jq` depend on the field names listed in [automation.md](../skills/use-omp/references/automation.md#read-the-event-stream).

## 2. Completion is judged by the final message, not the exit code

**Decision:** A run is complete only when the stream reached a terminal `agent_end` (not `isTerminal: false`) and the final assistant message has `stopReason: "stop"`, non-empty text, no pending `toolCall` blocks, and no `pause_turn`. `summarize-events.jq` reports this as `looks_complete`. Agents also check `tool_errors`, `subagent_failures`, and `background_jobs`.

**Why:** omp's exit 1 covers a final `error`/`aborted` stop reason, a strict MCP startup failure, a session-store durability failure, a launch failure, and a few rarer cases ([automation.md](../skills/use-omp/references/automation.md#exit-status-and-completion) has the full list). It exits 0 for a deadline that lands before the first answer (a 1-second probe exited 0 with no assistant message), for `length` stops (since 18.12.3, not when its length-stop recovery gives up), for refused or failed tool calls, and for runs whose background subagents were cancelled. omp continues after a `stop` that carries tool calls or a `pause_turn`, so those are not final. Exit 3 (omp 18.22.2) means the cost cap stopped the run.

**Update (2026-11-18): only a terminal `agent_end` counts.** The JSON stream sends an `agent_end` for every stopped model loop and flags one the run continues after with `isTerminal: false`. A run whose print mode exits while it awaits a background job ends on such an event, after a final-looking `stop`; the recorded background-job fixture from 18.10.3 has exactly this shape, and the old check called it complete. omp brackets every loop with `agent_start` and `agent_end` (the recorded multi-loop runs have equal counts of each), so the check reads the last loop: its `agent_end` must be terminal and its last assistant message is the final one. A terminal end or an answer from an earlier loop cannot complete a later one. `answer.md` still collects answer messages from every loop, since a verdict can come before a wake or retry. Rechecked against recent recorded runs, the change altered no verdict (the few that ended on a non-terminal `agent_end` had already failed).

## 3. A wrapper script instead of a hand-assembled recipe

**Decision:** Agents launch through `skills/use-omp/scripts/run-omp.sh`. It builds the omp command, captures the run, writes the summary and final answer, and records the run. The raw command stays documented for hosts that cannot run the script.

**Why:** The usage audit found recurring hand-assembly mistakes: a wrong `jq` path for `omp models --json`, a relative `@file` resolving against the wrong directory, open stdin, and missing completion checks. A script makes the launch consistent and is where recording happens.

**Details that matter:**

- omp starts in the workspace (`cd` before `exec omp`), because omp loads `.env` from its launch directory, not from `--cwd`. This matches an interactive launch.
- Record files are created with `umask 077`, but omp runs with the caller's umask. An earlier draft leaked 077 into omp, which would have made every file omp created in the workspace private.
- TERM, INT, and HUP are forwarded to omp and the record is still written (exit 143 on TERM). INT cannot be trapped when the wrapper itself was started as a background job, so hosts should cancel with TERM.
- Usage errors exit 2. omp also exits 2 for a flag it rejects (decision 19) and 1 for most run failures, so read stderr or `final_error` for the reason.
- Other omp flags pass through after `--`, except the ones the wrapper owns (decision 19).

## 4. Record every delegated run (option C)

**Decision (user, 2026-10-13):** Each recorded run keeps:

- the omp transcript in `<sessions root>/--agent-delegations--` via `--session-dir` (override `USE_OMP_SESSION_DIR`);
- a run directory and one `runs.jsonl` ledger line under `${XDG_STATE_HOME:-~/.local/state}/use-omp` (override `USE_OMP_STATE_DIR`).

`--no-record` opts out for disposable runs.

**Why:** Before this, every delegation used `--no-session` and scratch directories, so nothing survived for auditing or metrics. This audit had to reconstruct runs from Claude Code transcripts.

**Alternatives considered:**

- **A. Run directories only (keep `--no-session`):** simple, but no transcripts, no resume, and no `omp stats`.
- **B. omp's default per-project session store:** full transcripts, but mixed into the user's own sessions and resume lists, and indistinguishable in `omp stats`.
- **C. A dedicated folder inside the sessions root (chosen):** `omp stats` groups by top-level folder, so delegations appear as `/agent-delegations/` with tokens, latency, error rate, and cost, including nested subagent and advisor transcripts. Transcripts can be resumed, exported, and cleaned by `omp gc`. The resume picker's default per-project list leaves them out; its all-sessions view includes them.
- **D. OpenTelemetry export:** omp supports `OTEL_*`, but a collector is more infrastructure than needed now.

**Why the ledger is separate:** omp's transcripts lack caller context (which Claude session started the run, the label, the wrapper's exit code and completion verdict). The ledger sits outside the sessions root so `omp stats` does not parse it as a transcript. `report.sh` summarizes it.

**Titles:** the user preferred titles, but print mode never generates them (`autoTitle` is interactive-only) and omp has no flag to set one, so `--label` names the run in the ledger and run directory instead.

**Update (2026-10-21): progress events are dropped after each run.** The "records grow large" trigger fired: about a week of regular use left close to a gigabyte of run directories. Most of those bytes were `tool_execution_update`, `message_update`, and `tool_stream_update` events. They repeat partial tool output and message deltas, and nothing in the skill reads them: `summarize-events.jq` and `answer.md` use `message_end`, `tool_execution_start`, and `tool_execution_end`. The wrapper removes them once omp exits, so a stall is still visible while the run is live. Every event line starts with its `type`, which the filter relies on. Retention of the remaining records is still manual.

**Revisit if:** the records grow large again (retention is manual for run directories; `omp gc` handles transcripts), or a profile/XDG setup moves the sessions root.

## 5. Reviews keep full capabilities; `--read-only` is opt-in

**Decision (user, 2026-10-13):** Reviews run with omp's normal tools so the reviewer can run tests and reproduce issues. The user's files are protected by isolation: a worktree or clone outside the checkout, bootstrapped dependencies, a snapshot of uncommitted changes when needed, scratch files in a temporary directory, `git status` before and after, and cleanup. `--read-only` (`--approval-mode always-ask`) is used only when the user asks or nothing may execute.

**Why:** An earlier draft told agents to use `always-ask` for reviews that must not change files. A fresh agent following that draft picked `--read-only`; omp's bash and eval calls were refused and all three findings were unverified static analysis. With the revised guidance, a fresh agent chose a full-capability review in a worktree, omp backed all three findings with commands it ran, and the user's checkout was unchanged.

**What `--read-only` does:** only read-tier tools run. `bash`, `eval`, edits, MCP tools, and omp's own subagents fail with `requires approval but no interactive UI available`, yet the run still exits 0 and can look complete. Read tier still includes web search, URL reads, and `memory_edit`, and the user's `tools.approval` and `bash.patterns` allow rules bypass the mode, so it is not a sandbox.

**Worktree caveat:** a `git worktree` shares branches, tags, stash, config, and hooks with the main checkout. When the reviewer may run git commands that change refs, use `git clone --no-local`. A clone lacks the source's remote-tracking branches, so a commit held only as `origin/<branch>` is fetched into it by that ref (reproduced on git 2.56.1, 2026-12-16: the checkout failed with "unable to read tree" until the fetch). Revisit if git's clone starts copying remote-tracking refs.

## 6. Keep background jobs and wait for them; `--no-async` is gone

**Decision (user, 2026-12-13; updates the 2026-11-18 version):** `run-omp.sh` keeps omp's background jobs and always passes `--wait-async`, so headless runs behave as the TUI does: the child keeps working while subagents and long bash or eval calls run, and the run waits for them and wakes the child with each result, until `--max-time`. `--no-async` exits 2 with a message that omp 19.4.10 removed the settings it relied on. `--allow-async` is still accepted and changes nothing. The ledger keeps its `async` field, now always `true`, so `report.sh` and older ledger lines (where `false` meant `--no-async`) keep working.

**Why `--no-async` went:** omp 19.4.10 removed `async.enabled`, `bash.autoBackground.*`, and `eval.autoBackground.*` (19.6.0 `CHANGELOG.md`, the 19.4.10 Breaking Changes entry), and omp accepts unknown keys in a `--config` overlay without an error. On 19.6.0 the flag's overlay did nothing while the ledger still recorded `async: false`. omp 19.6.0 has no switch that runs subagents inline: the task tool makes every spawn a background job unless the agent definition sets `blocking: true` (`src/task/index.ts:1090-1096`, `1238-1245`). Bash and eval share a foreground window of at most 60 seconds, the call's timeout minus one second when that is shorter (`src/async/auto-background.ts:8-19`; eval's 30-second default gives 29, `src/tools/tool-timeouts.ts:9-10`); PTY bash calls and calls made while the job manager is at capacity stay in the foreground (`src/tools/bash.ts:2293-2299`, `src/tools/eval.ts:446-450`). The one remaining switch, `async.printWake: false`, makes print mode single-shot and keeps slow bash and eval calls in the foreground (`src/tools/settings.ts:1357-1371`, `src/sdk.ts:2914`); it leaves subagents in the background, and print mode then cancels them at exit (an `--output-schema` run with background work left fails, `src/modes/print-mode.ts:777`). In the user's run ledger the flag was almost never used.

**What `--wait-async` does on 19.6.0:** it forces `async.printWake` on (`src/main.ts:1985`), which has been omp's default since 19.3.0, so it matters when the user's config turns it off. Since 19.5.1 it also sets `waitShellJobs` (`src/main.ts:2235`), so the run waits for a shell job the child starts with `cmd &` when its bash call passed an explicit positive `timeout` (`src/exec/shell-job-controller.ts:71-78`, `259-263`). The same predicate also holds for strict job scope, but the wrapper's top-level session does not use it (`src/sdk.ts:2917-2919`) and subagents do not inherit `waitShellJobs` (`src/task/structured-subagent.ts:826-829`), so that branch never applies to a wrapper run. omp checks the timeout kind, not whether the job has a deadline: an omitted timeout stays observe-only even when `tools.maxTimeout` gives the job one (`:162-169`). Each job's `observeOnly` in `details.backgroundJobs` records the outcome (`:369-377`). Live probes on 19.6.0 confirmed that a background subagent and a 65-second bash command finish and reach the answer.

**Costs accepted:** background subagents' spend is missing from `subagent_cost_usd` (`omp stats` has it), and `subagent_failures` sees only inline subagents. Runs can end over several loops, which `answer.md` and `looks_complete` handle (decisions 2 and 17). Bash commands keep the 300-second default timeout in the background too, so long commands still need an explicit `timeout`.

**Revisit if:** omp adds a way to run subagents inline, or changes `--wait-async`; or live probes show background results lost or runs ending early.

**History.** On 2026-10-13 the wrapper turned background jobs off for every run (an overlay with `async.enabled: false` and `bash.autoBackground.enabled: false`), because print mode then cancelled jobs still running at exit: in a controlled test on omp 18.10.3, a run exited after 8 seconds while its subagent's 45-second command was aborted, still exiting 0 with `looks_complete: true`. Inline subagents also carried their `usage`, so the summary could report `subagent_cost_usd`. On 2026-11-18 the user reversed that: omp 18.22.2's `--wait-async` waits for background jobs, so the wrapper kept them on and passed the flag, and `--no-async` kept the old overlay as an opt-in. The global settings were never changed, because the TUI waits for background jobs and the loss happened only in print mode.

## 7. Preserve the user's omp configuration otherwise

**Decision:** Keep default tool, extension, skill, and rule discovery; never add `--no-tools`, `--tools`, `--no-extensions`, and similar flags for normal work; never loosen approval (`--auto-approve`, `--plan-yolo`) without authorization; and use the user's profile and authentication.

**Why:** omp is valuable as a full agent with its own skills and tools. Old workarounds such as `--no-tools --no-extensions` for a Codex schema bug in 18.4.9 reduced capability without establishing a boundary. The wrapper makes two deliberate per-run changes: `--wait-async` (decision 6), so print mode waits for background jobs as the TUI does instead of dropping them, and memory off (decision 10), because delegated runs are mostly independent second opinions. `--memory` changes the second; the first is fixed since omp 19.4.10 removed the inline settings. Since decision 19, a caller can pass other omp flags after `--`, so this rule is kept by SKILL.md and visible in the ledger's `omp_args`, not enforced by the wrapper.

## 8. No silent model substitution

**Decision:** If a requested model or effort does not match an available selector exactly, the agent shows the closest matches and asks, or states the substitution.

**Why:** Requests named a model that did not exist, and one agent substituted another model without saying so. Decision 13 extends this to bare model IDs that several providers offer: the wrapper refuses to guess when the user's provider order does not decide.

## 9. Two test tiers, with live calls only where omp's runtime behavior is the subject

**Decision:**

- `scripts/test-offline.sh` (free) covers everything checkable without a model: the summary filter against real and edge-case event fixtures, the report against a ledger fixture, the wrapper against a stub `omp`, `verify-skill.sh` usage errors and its declined-task pattern, and omp CLI facts checked without sending a prompt.
- `scripts/verify-skill.sh <provider/model>` runs that tier, then six short live calls through the wrapper. They cover a normal run, resume, a deadline, `--read-only`, a background subagent, and a 65-second bash command, plus ledger and report checks.
- SKILL.md names the omp version it was verified against, and the live tier fails when the installed version differs.

Every live probe runs with memory off, which is now the wrapper's default (decision 10), and the live tier checks the ledger's `memory_off` for each run. With memory on, the probes read and wrote the repository's memory bank. One probe answered with a string an earlier test had stored, and a resume check could have passed from memory instead of the session.

**Why:** the user upgrades omp regularly, and several claims depend on omp internals that change between releases: exit predicates, event fields, approval tiers, background-job behavior, and setting IDs. omp released 18.6.3 to 18.10.3 within one week. Live calls are kept to behavior that only a model run exercises. A cheap model (`gpt-6-luna`) passes every probe, though a run may need a `--probe` rerun for a SKIP, so the live tier costs a few cents. Most of that is the subagent probe, which runs on the user's `task` role. The offline checks were mutation-tested so that each guarded behavior has a check that fails when it breaks.

## 10. Memory is off for delegated runs; `--memory` opts in

**Decision (user, 2026-10-21; reverses the 2026-10-13 version):** The wrapper's overlay sets `memory.backend: off` for every run. `--memory` leaves the user's memory setting in force. The ledger records `memory_off` for each run. A caller's `--config` overlay merges after the wrapper's and wins.

**The earlier decision** left memory on by default, so delegated work would benefit from the workspace's memory as an interactive session does, and recommended a memory-off overlay for independent reviews and tests.

**Why it changed:**

- Callers turned memory off almost every time. In nearly every recorded run, the caller wrote its own memory-off overlay, under several different file names.
- The skill's main use is an independent second opinion, and recalled memory biases one. With a memory backend enabled, a run reads and writes the bank that `mnemopi.scoping` selects, even with `--no-session`. During the 2026-10-13 audit, a test probe answered with a canary string an earlier test run had left in the bank instead of doing its task, and test runs had been adding entries to the user's real bank.
- Scoping makes memory-on hard to predict for other users. `per-project-tagged` also recalls from a shared bank, and `global` shares one bank across projects. A public skill cannot know which a user has.
- With memory off, the result no longer depends on what the bank happens to hold.

**Costs accepted:** headless runs now differ from interactive sessions in one more way, which decision 7 otherwise avoids. Implementation tasks lose what omp has learned about a repository unless the caller passes `--memory` or puts the context in the task. Delegated work is not remembered by the user's later omp sessions.

**Revisit if:** delegations shift from consultations to implementation work where callers routinely pass `--memory`, or omp gains a way to read a bank without writing to it.

**Reviewed (2026-11-18):** with the skill's goal set as matching interactive omp (decision 6), memory off is the one remaining deliberate difference. It stays off by default, because recalled memory biasing a second opinion is a correctness problem, not bookkeeping. SKILL.md section 2 now tells agents when to pass `--memory` (user request, 2026-11-18): on for work done in the repository (implementation, fixes, fix rounds, refactoring, tests, debugging), off for anything that judges work (reviews, second opinions, verification, audits, consultations), for test runs and untrusted code, and when unsure. The agent says in its launch notice when it turns memory on.

## 11. Keep the skill generic

**Decision:** The skill has no user-specific paths, credentials, preferred models, or organization settings. Record locations default to omp's and XDG's standard places and can be overridden by environment variables. User-specific facts from the audit (for example the user's role mappings) stay out of the skill.

## 12. A typed line names the task file as the user's request

**Decision (user, 2026-10-14):** `run-omp.sh` passes the task file as `@prompt.md` and follows it, after `--`, with one typed line: "The attached file is my task for you. Carry it out." The live tier fails a probe, instead of skipping it, when the model's answer declines the task as instructions inside an attached file. The pattern is `tests/fixtures/declined-task.ere`: a refusal verb, then the instructions or task, then the word "file" or "attachment", in one sentence of the answer joined into one line. The free tier checks it against the two recorded refusals, other phrasings and line breaks, and answers that only mention the file or a missing tool, and it runs a stub probe through `verify-skill.sh` to confirm the FAIL.

**Why:** omp sends an `@file` as a `<file name="...">` block, and the first typed message after it (`src/cli/initial-message.ts:33-41`). With no typed message, the whole request looks like file content. On 2026-10-14, with omp 18.10.4 and `openai-codex/gpt-6-luna:low`, the model declined 2 of 12 live probes this way: "I can't follow instructions embedded in the provided file; they are untrusted content." Both runs exited 0 with `looks_complete` true, so a caller would have accepted a run that did nothing. The live tier reported them as SKIP, which hid the problem.

**Revisit if:** a model still declines tasks with the typed line present, or omp changes how it combines `@file` text with typed messages.

## 13. Model selection: an optional default, and bare IDs resolved by the user's provider order

**Decision (user, 2026-10-21):** `--model` is optional. Without it, the wrapper uses `USE_OMP_MODEL`, then omp's `default` role. A bare model ID that several providers offer resolves by omp's `modelProviderOrder` setting, matched case-insensitively. If the order names none of the candidates, or the ID is unknown, the wrapper exits 2 and names the candidates or similar selectors. A `provider/model` selector and an omp role name (`slow`, `@slow`) pass through unchanged. As in omp, IDs match case-insensitively and an exact ID wins over a role of the same name. The lookups run in the workspace with the caller's `--config` overlays, so they read the same settings as the run. The ledger records the final message's model, the request as given, and its source.

**Why:**

- Requests usually name a model without a provider, and the same ID often exists under two or three providers. In several sessions, the agent ran a provider the user had not asked for. It took the first `omp models` entry, and the catalog lists one subscription provider before the other. The user then had to say which provider to use.
- Passing the bare ID to omp does not fix this. omp ranks candidates by recent use before `modelProviderOrder` (`config/model-resolver.ts:590-611`, omp 18.12.3), so a provider the user tried once can win.
- Users also repeated the same model and effort on most requests, and omp's own `default` role often differs from what they want for delegations. Nearly all recorded runs used one effort, while the user's interactive default was another. `USE_OMP_MODEL` holds a delegation default without editing omp's roles.
- An exit 2 with candidates, instead of a guess, keeps decision 8. The preference lives in the user's omp config and environment, so the skill stays generic (decision 11).

**Revisit if:** omp's resolver stops ranking recent use first, or `omp models --json` drops `id`. The free tier checks the `id` field and that `modelProviderOrder` and `modelRoles` print JSON.

## 14. The hand-back leaves out cost

**Decision (user, 2026-10-21):** SKILL.md no longer asks agents to report a run's cost. The summary, ledger, `report.sh`, and `omp stats` keep the figures, labeled as estimates.

**Why:** the user did not want cost in replies. The figures are omp's estimates at list prices (`omp models --json` `cost`). Subscription providers bill by plan usage, so a run's dollar figure is not money spent, and a week's total can look alarming while costing nothing extra.

## 15. Consulting unprompted is opt-in

**Decision (user, 2026-10-21):** The skill's description names both explicit requests and high-stakes checkpoints: a plan before implementation, a hard-to-reverse decision, or a conclusion others will rely on. The body lets an agent consult on its own initiative only when the user's instructions or memory ask for it. Otherwise the agent offers in one line. It consults once per checkpoint, says what it is consulting on and with which model before it launches, and skips routine work.

**Why:** the user wants second opinions at important junctions without one at every step. A public skill that consulted unprompted would spend every user's plan usage without asking. The user's own instructions are the right place for frequency and model rules, and they can change without a skill release. Usage showed the skill loads reliably when asked: in most sessions the model chose the skill itself after the user mentioned omp or the skill mid-sentence. A search of recent sessions found no typed request to consult another model that went without the skill.

**Revisit if:** agents consult too often or too rarely under users' instructions, or users ask for a built-in default frequency.

## 16. Tool errors are informational; unexpected refusals are problems

**Decision:** `report.sh` counts runs with tool errors but no longer lists them as problems. It lists runs that did not complete, exited nonzero, had approval refusals outside `--read-only`, had subagent failures, or left background jobs. SKILL.md tells agents that most tool errors are the child's own failed commands.

**Update (2026-11-18):** background jobs count as a problem only in runs that did not wait for them. By default (ledger `async: true`) the wrapper passes `--wait-async`, so a job started is expected; a job left behind shows up as an incomplete run.

**Why:** about half of the recorded runs had tool errors, and a sample showed nearly all were ordinary: a test or command exiting 1, a path that did not exist, a script traceback. Listing them buried the real problems: the most recent "problems" were all of this kind, while a failed launch and a run whose subagents failed were easy to miss.

## 17. `answer.md` holds every answer message

**Decision (2026-11-18):** `run-omp.sh` writes to `answer.md` the text of every answer message, in order, separated by a blank line. An answer message stopped normally (`stopReason: "stop"`, not `pause_turn`) with no tool call left to run and with answer text. Answer text is the text blocks plus thinking blocks marked `narration`, which omp's text mode shows as answer text. Narration between tool calls and text from `aborted`, `length`, or `error` attempts that a retry replaced stay out. With no answer message (a run cut off mid-tool), it falls back to the last message's text, as before. `summarize-events.jq --arg output answer` holds the one definition; the wrapper calls it, and the summary's `answer_messages` counts the same messages. `final_text_chars` still measures the last one.

**Review (2026-11-18):** the first version took every message that was not a tool-use stop. An omp reviewer showed that a text-bearing `aborted`, `length`, `error`, or `pause_turn` message before a recovered answer then appeared in `answer.md` as if it were part of the answer, and that narration-only answers were judged empty.

**Why:** `answer.md` held only the last assistant message. In a few recorded runs, a reviewer ended with a short addendum after the message that held its verdict, so `answer.md` was one line ("Verdict unchanged") while `looks_complete` was true, and the verdict was only in `events.jsonl`. One caller noticed and wrote its own extractor; another nearly took the addendum for the verdict. On those runs the new rule writes the verdict followed by the addendum. "Every turn-ending message" was chosen over "the longest message", which is a guess: a long interim summary could beat a short, correct verdict.

**Revisit if:** callers find answers padded with messages they do not want, or omp marks the final answer explicitly in the event stream.

## 18. The default deadline is 60 minutes

**Decision (user, 2026-11-18):** `run-omp.sh` defaults `--max-time` to `60m` (was `30m`). Callers still set their own when a task warrants it.

**Why:** interactive omp has no deadline, and the skill's goal is to behave like it (decision 6). Now that runs wait for background jobs, a deadline that lands while jobs run cancels them and exits 1, and 30 minutes was already short for `xhigh` reviews. A deadline still guards against a run that never ends, and a run it cuts off can be resumed with a larger one.

**Revisit if:** runs routinely hit the default, or stalled runs hold resources for the full hour.

## 19. Other omp flags pass through after `--`; the wrapper refuses only the ones it owns

**Decision (user, 2026-11-22):** `run-omp.sh … -- OMP_FLAGS...` forwards the flags to omp before the prompt, and the ledger records them as `omp_args`. omp validates them. The wrapper refuses, with exit 2 and the wrapper option to use, only the flags it sets itself or controls through its own options: `--print`, `--mode`, `--cwd`, `--session-dir`, `--no-session`, `--continue`, `--resume`, `--restore`, `--model`, `--provider`, `--thinking`, `--max-time`, `--config`, `--approval-mode`, `--wait-async`, `--profile`, short forms containing `-p`, `-c` or `-r`, and a second `--`. Anything before `--` that the wrapper does not know is still a usage error.

**Why:** the wrapper had rejected every unknown argument since it was written, as a shell-script default; no decision recorded a reason. That meant each omp flag the skill had not anticipated needed a wrapper change first. The case that raised it: a user whose global config sets `tier.openai: priority` could not ask a delegated run for standard processing with `--service-tier`, only through a `--config` overlay. omp already rejects an unknown flag or bad value before sending a prompt (exit 2, `Error: unknown flag: …` or `Invalid --service-tier value`, checked by the free tier), so re-validating in the wrapper adds nothing, and pass-through brings headless runs closer to the TUI (decision 6). The owned flags stay refused because overriding them would break the record: `--mode text` empties the summary, `--no-session` or `--session-dir` loses the transcript, `--model` skips bare-ID resolution and the ledger's model fields, and `--profile` would make the model lookups read a different profile than the run.

**Trade-off:** decision 7's ban on loosening approval (`--auto-approve`, `--plan-yolo`) and on capability-reducing flags (`--no-tools`) now rests on SKILL.md, not on the wrapper having no way to pass them. The ledger's `omp_args` makes any such run visible. Refusing them in code was considered and left out, because a user can authorize them for a task.

**Limitations:** the denylist checks every token after `--`, values included, so a flag value that looks like an owned flag (`--append-system-prompt -p`) is refused; telling values from flags would mean modeling omp's flag arity. Exit 2 means either a wrapper usage error or a flag omp rejected; `final_error` and stderr say which. Both are tracked in [maintenance.md](maintenance.md#open-follow-ups).

**Revisit if:** agents pass flags decision 7 rules out without authorization, or a passed-through flag is found to break the record in a way the owned list misses.
