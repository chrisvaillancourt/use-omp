---
name: use-omp
description: "Consult another model through omp (Oh My Pi) for an independent second opinion, or delegate a task to it. Use when the user asks to consult, ask, or have another model review or double-check work; at a high-stakes checkpoint (a plan before implementing, a hard-to-reverse decision, a conclusion others will rely on) when the user has asked for such consultations; or to resume an omp session or troubleshoot an omp integration. Not for routine edits or facts you can check directly."
---
# Use omp from another agent

Run omp as a separate agent process, not as a bare model API. It can read and modify files, execute commands, and use configured external services. A call does not inherit your conversation or your tool restrictions automatically.

## When to consult without being asked

Use this skill when the user asks you to consult, ask, or delegate to omp or to a model omp provides. Consulting on your own initiative is opt-in: do it only when the user's instructions or memory ask for second opinions at checkpoints, and follow any frequency or model they set there. Otherwise, at a checkpoint that qualifies, offer a consultation in one line and carry on.

A checkpoint qualifies when a mistake would be costly and the work is ready to judge:

- a plan or design, before implementation starts;
- a decision that is hard to reverse, such as a migration, a deletion, a merge, or a published change;
- a conclusion, data claim, or deliverable that someone else will rely on.

Skip routine edits, questions that a test or a source check settles, and work that has not changed since the last consultation. Consult once per checkpoint. Before launching, say in one line what you are consulting on and with which model, so the user can stop it. Run it in the background when the host allows, and keep working on whatever does not depend on the answer.

## 1. Establish the execution contract

Before launching, identify the target workspace, task, permitted changes, expected deliverable, and verification. For a review, say explicitly whether files may change. For implementation, assign disjoint ownership if another agent is editing concurrently; use an isolated worktree when appropriate.

Resolve the installed executable with `command -v omp` and check `omp --version`. This skill was last verified against omp **19.6.0**; on a different version, read `omp --help` before relying on the flags below.

Choose the model from what the user said:

- **No model named:** omit `--model`. The wrapper uses `USE_OMP_MODEL` when it is set, and otherwise lets omp's `default` role decide. If the user named only an effort ("with xhigh reasoning"), pass `--thinking` alone.
- **A bare model ID** (`some-model`, or `some-model:high`): pass it as given. The same ID can appear under several providers. The wrapper then picks by omp's `modelProviderOrder` setting, read the way the run will read it (the workspace's config plus any `--config` overlays), and prints `model=<selector>` to stderr. With no order set, it exits 2 and lists the candidates: show them to the user and ask which provider to use. If the user wants that choice to stick, suggest `omp config set modelProviderOrder '["provider-a", "provider-b"]'`. Never take the first entry from `omp models`: that order is the catalog's, not the user's preference.
- **A `provider/model` selector or an omp role name** (`slow`, `@slow`): pass it as given. omp resolves a role with the role's own effort.

If a bare ID matches no available model, the wrapper exits 2 and lists similar selectors. A `provider/model` selector goes to omp unchecked; omp requires an exact ID or alias, and an unknown one exits 1 with `Model "…" not found` and a near match if it has one. `omp models find <pattern>` searches the catalog. Neither the wrapper nor omp checks that the effort suits the model. Show the alternatives and ask, or state the substitution in your reply. Never substitute silently. Do not copy a model name from an example without checking availability. To list exact selectors yourself, use `omp models --json | jq -r '.models[].selector'` (the output is an object with a `models` array, not a bare array). A catalog entry alone does not prove authentication or access.

Use the user's existing installation, profile, and authentication. If omp is absent, consult the [upstream installation instructions](https://github.com/can1357/oh-my-pi#install) and follow the host's installation policy. For authentication failures, use the installed `omp login --help` flow with the user; keep credential values out of prompts, command arguments, and logs.

Done when the executable, workspace, model (or the decision to use the default), reasoning effort, profile (if any), and authorized scope are known.

## 2. Preserve the normal capabilities

Use the same OS user, project working directory, relevant environment, and omp profile as the intended interactive session. Set `--cwd` explicitly: a caller's temporary scratch directory will not supply the target project's instructions. Match any intentional config overlays or launch options; do not introduce a fresh profile to fix an unrelated failure.

Keep default tool, extension, skill, and rule discovery enabled. For normal-capability calls, omit `--no-tools`, `--tools`, `--no-extensions`, `--no-skills`, `--skills`, `--no-rules`, `--no-lsp`, and `--no-pty`. Avoid replacing the normal system prompt; put the task and constraints in the user prompt instead.

Set reasoning effort with `--thinking <level>` (`off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`, `persistent` on models that support it, or `auto`) when the user names one or the task warrants it. Without it, omp resolves effort through its own chain (selector suffix, role and model defaults, then the global setting, though a global `auto` or `persistent` outranks the model default), so pass it whenever effort must be fixed. A `provider/model:level` selector suffix also works; an explicit `--thinking` overrides it.

Headless is not identical to interactive (omp 19.6.0):

- Background jobs work as in the TUI: task subagents start as background jobs (unless their agent definition sets `blocking: true`), and a bash or eval call still running after its foreground window (at most 60 seconds, less when the call's timeout is shorter), such as a long test suite, moves to the background. No setting runs subagents inline. The child keeps working while they run. Print mode waits for those jobs and wakes the child with each result, as the TUI does, unless the user's config sets `async.printWake: false`; then it ends the run when the primary agent's turn ends and cancels any job still running, still exiting 0. The wrapper passes `--wait-async`, which forces the wait on until `--max-time`. A shell job the child starts with `cmd &` holds the run only when that bash call passed an explicit positive `timeout`, so tell the child to pass one when the run must wait for such a job; otherwise the job is observe-only. The task needs no "wait for your subagents" or "no background jobs" line. Bash commands keep omp's tool timeout (300 seconds by default) whether they run inline or in the background, so for longer commands such as a slow test suite, tell the child to pass a larger `timeout` to bash. When launching omp directly, pass `--wait-async`. Unfinished todos do not prompt the agent to continue.
- `--model` and `--thinking` replace the run's `default` role. omp's own subagents use their configured role (for example `task` or `smol`) when the user has one; an unconfigured role falls back to the run's `--model` and possibly its `--thinking`.
- The task file arrives as a `<file name="...">` attachment. Without a typed message, a model can decline its instructions as untrusted file content, so the wrapper adds one line after it: "The attached file is my task for you. Carry it out." When launching omp directly with `@file`, add a line like it after `--`. Write the file as direct instructions to the agent.
- Print mode leaves the TUI's color and LaTeX formatting guidance and the personality section out of the system prompt.
- Tool-call intent tracing is off unless `tools.intentTracing` is set: the TUI asks the model to state each tool call's intent, and print mode does not. The difference saves tokens and changes nothing the summary reads.
- `ask` is unavailable, extension prompts get default answers, `--restore` is interactive-only, and print mode ignores `plan.defaultOnStartup`, so an interactive plan-first setting is not a headless review gate.
- With a memory backend enabled, a run reads and writes omp's memory, even with `--no-session`, so earlier runs, including test runs, can surface in its context; in one test a probe answered from memory instead of doing its task. The wrapper turns memory off for each run by default (`memory.backend: off` in its overlay). Choose per run, using the guidance below. [automation.md](references/automation.md#records-and-metrics) covers how memory banks are scoped.
- omp loads `.env` from the directory it was launched in, not from `--cwd`. The wrapper starts omp in the workspace, as an interactive launch would.
- `--max-time` also counts startup, including up to 30 seconds of waiting for MCP servers. A server that is not ready loses its tools for the run.

When to turn memory on (`--memory`): memory carries what omp has learned in earlier sessions in that workspace, such as build and test commands, conventions, layout, and past gotchas. That helps when the child should act like an experienced contributor, and it hurts when the child's value is that it comes to the work fresh. Decide by what the run is for:

- **Turn it on** for work done in the repository: implementing a change, fixing a bug or a failing test, a fix round, refactoring, migrating code, writing tests, or a debugging session, especially in a repository omp has worked in before. Also when the user asks for it, or when the task depends on context from earlier omp sessions in that repository.
- **Leave it off** for anything that judges work: a review, a second opinion, verifying a claim or a fix, an audit, or a consultation on a plan or decision. Recalled conclusions from earlier runs bias those, and a reviewer that remembers the author's reasoning is no longer independent. Leave it off too for test or probe runs, for untrusted code (what the run learns is written to the bank), and when the task's content should not be remembered.
- **Mixed or unsure:** leave it off and put the context the child needs in the task. If the user has said how they want memory handled, follow that.

Pass the same choice again on `--resume`. State the choice in the one-line launch notice when you turn memory on, so the user can object.

Approval: omp's default `tools.approvalMode` is `yolo`, so a headless child runs read, write, and exec tools without asking, as an interactive session does. When a tool does need approval and no UI exists, the call fails with a tool error; it neither hangs nor auto-approves, and the process can still exit 0. Do not add `--auto-approve`, a more permissive `--approval-mode`, or `--plan-yolo` without explicit authorization.

Reviews keep full capabilities. Running tests, scripts, and commands is how a reviewer proves that an issue exists, so do not restrict tools for a review. Protect the user's files by isolating the review instead:

- Point the workspace at a copy of the code under review outside the user's checkout, not at a checkout with someone's uncommitted work. `git worktree add --detach <path> <commit>` gives separate files but shares the repository's branches, tags, stash, config, and hooks, so a child that runs `git stash`, `git branch -D`, or `git commit --amend` there still changes the user's repository. When the child may run git commands that change refs, use `git clone --no-local <repo> <path>` and check out the commit instead. A clone copies the source's own branches and tags, not its remote-tracking branches, so a commit the source holds only as `origin/<branch>` (a fetched pull request head) is missing from it: bring it over with `git -C <path> fetch origin refs/remotes/origin/<branch>`, then check out the commit by its SHA or as `FETCH_HEAD`; the fetch creates no `origin/<branch>` name in the clone.
- A fresh worktree or clone has no untracked files: no `.env`, virtual environment, `node_modules`, or local config. Bootstrap dependencies the project's documented way and copy only the untracked files the review needs, so tests can run.
- To review uncommitted or untracked changes, carry them into the copy (for example `git -C <repo> diff HEAD | git -C <path> apply`, then copy the untracked files) and say in the result that the review covers that snapshot.
- Tell the child to leave tracked files unchanged and to keep scratch files and repro scripts in a temporary directory.
- Ask it to back each finding with evidence: the command it ran and the output, or a `file:line` citation.
- Compare `git status` in the user's checkout before and after.
- Keep one worktree or clone per review across rounds, and remove it (`git worktree remove <path>`) only after the last follow-up. Headless omp refuses to `--resume` a session whose workspace directory is gone. For a new round on a new commit, move the same copy to it (`git -C <path> checkout --detach <commit>`, then bootstrap again) instead of removing it and adding another.

`--read-only` is opt-in. Use it (it adds `--approval-mode always-ask`) only when the user asks for it or nothing may execute at all, such as untrusted code. Its effects and side effects:

- Only read-tier tools run. `bash`, `eval`, file writes and edits, MCP tools, and omp's own subagents fail with `requires approval but no interactive UI available`.
- The child can read and reason but cannot run tests or reproduce an issue, so its findings are unverified static analysis. Tell it this in the task so it does not waste turns on refused calls, and report the review as static.
- The refused calls appear in `tool_errors` (and as `approval_refusals` in the ledger), yet the run still exits 0 and can look complete.
- It is not a sandbox. Read tier still includes web search, URL reads, and `memory_edit`, and the user's `tools.approval` allowances and `bash.patterns` allow rules let matching calls through.

If the review cannot be isolated and the user's uncommitted work must not be touched, ask the user whether to isolate first or accept a static `--read-only` review.

The parent agent's permission policy is not a sandbox for the child. CLI tool filters, approval modes, and prompt instructions are not OS security boundaries. For enforced read-only or no-network work, use an independently enforced environment that also restricts credentials and external-service access. If that environment cannot be provided, report the limitation before running sensitive work. If the host's own safety checks refuse an omp launch, report the refusal; do not work around it.

Done when the launch preserves the intended configuration and any capability differences are explicit.

## 3. Launch and collect the result

Write the task to a private UTF-8 file and launch it with the bundled wrapper. Set `skill_dir` to the directory containing this SKILL.md, `workspace` to the project directory (or review worktree), and `prompt_file` to the task file's path. Add `--model` only when the user named a model (section 1). The wrapper runs print mode with JSON events and closed stdin, starting omp in the workspace. It keeps the events, stderr, exit code, summary, and final answer in a run directory, and stores omp's transcript for `omp stats`, `--export`, and `--resume`. It appends one line per run to a ledger and prints the run summary as JSON:

```sh
bash "$skill_dir/scripts/run-omp.sh" --workspace "$workspace" --thinking medium \
  --max-time 60m --label "short purpose" --prompt-file "$prompt_file"
```

The variables stand for values you fill in. Where the host checks shell commands against an allowlist, as Claude Code does, write the literal script path, workspace, and prompt file into the command instead of shell variables or `$(…)`: those forms can send an otherwise allowed command to extra review or be refused outright.

The answer is in `answer.md` in the run directory, next to `prompt.md`, `events.jsonl`, `stderr.txt`, `exit.txt`, and `summary.json`. It holds every message in which the model ended its turn normally, in order, because a run can end with a short addendum after the message that holds the verdict; the summary's `answer_messages` counts them. The script writes `answer.md` at the end of the run, over anything the model wrote there, so a prompt that asks the model to save its full answer to a file names another path and asks for a final message that repeats the verdict. Narration between tool calls and partial attempts that a retry replaced stay out. The script prints `run_dir=<path>` to stderr as soon as it starts; read that run directory, not one found by a glob. Its exit code is omp's, and 2 means a usage error, including a model it could not resolve. Options:

- `--model MODEL` picks the model (section 1); without it, `USE_OMP_MODEL` or omp's `default` role decides.
- `--resume <session_id>` (from the summary) continues a recorded run. Pass the same `--workspace` and `--model`, `--thinking`, and any `--read-only`, `--memory`, or `--config` again, since they apply per run; the label may differ. The follow-up task needs only what is new (your findings, what to reconsider, the result you need), not the original brief. The session's workspace directory must still exist (section 2).
- `--no-record` makes a disposable run that leaves no transcript or ledger line.
- `--memory` keeps the user's omp memory setting; by default the run has memory off. Turn it on for implementation work in a repository and leave it off for reviews and second opinions (section 2).
- `--config FILE` adds an omp config overlay for the run (repeatable). Overlays merge in order after the wrapper's own, so a later one wins.
- `--no-async` exits 2: omp 19.4.10 removed the settings that ran subagents and long commands inline. `--allow-async` is accepted and changes nothing.
- `--max-time DUR` is the run's deadline (default `60m`).
- `--read-only` is opt-in; see section 2 for what it blocks.
- `-- OMP_FLAGS...` passes any other omp flag through, before the prompt, and the ledger records them as `omp_args`. omp validates them: an unknown flag or bad value exits 2 before any model call, with omp's `Error:` line in the summary's `final_error`. For example, the run inherits the user's `tier.*` service-tier settings, and `-- --service-tier default` asks for standard processing on an OpenAI-family model (`none` omits the parameter). Flags the wrapper sets or has its own option for (`--print`, `--mode`, `--cwd`, `--session-dir`, `--no-session`, `--continue`, `--resume`, `--restore`, `--model`, `--provider`, `--thinking`, `--max-time`, `--config`, `--approval-mode`, `--wait-async`, `--profile`) exit 2 and name the option to use. Passing a flag through does not lift section 2's rules: do not add `--auto-approve`, `--plan-yolo`, `--no-tools`, or similar without the user's say-so. Pass the same flags again on `--resume`.

`bash "$skill_dir/scripts/report.sh"` summarizes the ledger (completion rate, failures, durations). [automation.md](references/automation.md#records-and-metrics) gives the storage locations, the ledger fields, and the raw `omp` command for hosts that cannot run the script.

JSON mode matters even for one-off calls. The events file records each tool call, the edit targets, the model that answered, and the stop reason, and a stalled run shows its last event. Plain `-p` prints only the final message to stdout, so a stall or deadline leaves nothing there to inspect.

The deadline and thinking level are examples: choose ones that suit the task. Typical delegations take a few minutes, a long tail takes 15 minutes or more, and some take over an hour, so leave headroom. `--max-time` accepts seconds or a duration such as `600`, `10m`, or `1h`. If the deadline plus a minute of startup could reach the host's command timeout, or you do not know that timeout, start the wrapper as a background job the host tracks. To cancel it, send TERM: the wrapper stops omp and still writes the record. INT may be ignored when the wrapper was started in the background. How to wait depends on who launched the job:

- An agent the host wakes when a background job finishes (in Claude Code, the main session): wait for that notice and do other work meanwhile. Do not poll the run directory or the job's output file, and do not loop on `sleep`.
- An agent the host does not wake (in Claude Code, a subagent, whose run ends when its turn does): if the deadline plus startup fits under the host's foreground limit (600 s in Claude Code), run the wrapper in the foreground with the command timeout set above it. Otherwise start it in the background, keep working, then block once on `exit.txt` with a condition waiter that has its own timeout, such as `wait-for --file <run_dir>/exit.txt --timeout <max-time + 120 s>` where that helper is installed, or an `until [ -f <run_dir>/exit.txt ]` loop with a deadline. The wrapper writes `exit.txt` last, after `summary.json`, `answer.md`, and the ledger line, so they are complete once it exists.

`--max-time` is the deadline to rely on; GNU `timeout` is not part of stock macOS. Keep the process handle and collect its exit status; do not abandon an untracked background process. Independent runs can execute in parallel; each wrapper call gets its own run directory and session.

Pass task text through the file rather than interpolating it into shell code, and keep secrets out of it: the wrapper keeps a copy of the task in the run directory. Include:

- Goal and acceptance criteria.
- Relevant context the new session cannot know.
- Allowed files/actions and concurrent-work boundaries.
- Whether additional delegation is allowed. For bounded consultation, request no recursive delegation back to the calling agent.
- Required evidence and output format. Ask for the verdict or result in one final message.

Write the brief so it does not narrow the child by accident:

- Point to sources (paths, links, ticket keys, commands) rather than pasting your own extracts, and call any list of sources a starting point. A reviewer told that every claim must be "supported by the sources" checked only the listed ones and flagged claims it could have verified elsewhere.
- Do not tell the child what it cannot do ("you likely can't read Slack"). It has its own tools, MCP servers, and credentials, which can differ from yours, and one such brief made a child skip sources it could reach. When a prohibition is about one resource, name it; keep a category-wide limit ("no network writes") only when you mean the whole category.

What works well:

- Ask for evidence the child produced, such as commands and their output, not only conclusions. omp can run tests, write repro scripts in a temporary directory, and use its own subagents to cover several areas in parallel.
- For adversarial reviews, a high effort level (`high` or `xhigh`) is worth the time. `xhigh` runs commonly take 15 minutes or more and sometimes 40, so give them a `--max-time` of 45m to 60m.
- Iterate in the same session with `--resume` instead of starting over. Send your verification results back and ask the child to confirm, revise, or withdraw each finding.
- Run independent lanes in parallel, each with its own task file and label, rather than one omnibus prompt.
- The child loads omp's own skills, rules, and project instructions, not the calling agent's. Name any convention it must follow in the task.

Read [automation.md](references/automation.md) before launching omp without the wrapper (closing stdin, choosing session behavior, an absolute `@file`), writing your own event parser, handling deadlines, or maintaining a long-lived process.

Done when the child exits and you have the output, diagnostics, and exit status—not merely a successful spawn or a streamed text fragment.

## 4. Verify and hand back

Exit code 0 does not mean the task finished. A `--max-time` deadline can end the run with exit 0 and no final answer, and refused or failed tool calls also leave exit 0. Exit 1 covers a final `error` or `aborted` stop reason (including a deadline that interrupts a model turn, `Deadline exceeded`, and provider refusals or overloads, see [troubleshooting](references/troubleshooting.md#provider-refusals-and-overloads)) and also launch failures that never reach the model, such as a missing `@file` or a `--resume` whose workspace is gone. For those, `final_error` holds the reason; the full text is in `stderr.txt`. Exit 3 means omp's cost cap (`session.maxCost`) stopped the run. After a deadline, `--resume` the same session with a larger `--max-time` and ask the child to finish from the evidence it already gathered, rather than starting over. The summary's `looks_complete` is true only when the stream reached a terminal `agent_end` and the final assistant message stopped normally with text and no pending tool calls, so it is also true when the child declines the task ([troubleshooting](references/troubleshooting.md#a-refusal-that-looks-complete)); read the answer. Check `tool_errors` too. Most are the child's own failed commands, such as a failing test or a missing path, and need no action. A refusal (`requires approval`) or a missing tool can leave a "complete" answer resting on evidence the child never got. `write_targets` is a best-effort hint: it lists targets of successful `write`/`edit`/`ast_edit` calls (`agent://` entries are messages to omp's own subagents) but misses files changed through `bash`. For a review, `git status` before and after is the authority. `subagent_failures` counts inline subagents that aborted or failed; it does not see background subagents, so check that their results appear in the answer. A nonzero `background_jobs` is expected, since the wrapper waits for them; after a direct launch without `--wait-async` under `async.printWake: false`, or for an observe-only `cmd &` job, check that those jobs' results arrived before the run ended.

Treat the response as another agent's report, not proof of success. Check the requested evidence and any affected files or external state. For a review that should not change files, compare `git status` before and after. Distinguish a completed task from partial work, a refusal, a timeout, or an authentication failure. Do not re-run a potentially mutating request blindly after a failed or interrupted call; first inspect what it already changed.

For empty responses, stalls, missing tools, or provider errors, read [troubleshooting.md](references/troubleshooting.md). That reference separates an observed historical Codex schema bug from general launch guidance; do not permanently disable capabilities based on an old workaround.

Return the useful result, the verification you performed, the model that answered (`models` in the summary), remaining blockers, the run directory, and the session ID if follow-up is expected. Leave cost out unless the user asks for it; the summary's figures are list-price estimates, not charges. Never claim that headless capabilities exactly match an interactive session without comparing the effective setup.
