# Summarize an omp `--mode json` event file (verified against omp 19.6.0).
# Usage: jq -s -f summarize-events.jq events.jsonl                     # the summary, as JSON
#        jq -rs --arg output answer -f summarize-events.jq events.jsonl  # the answer text, as run-omp.sh writes answer.md
# A truncated final line makes jq fail; a stream cut at a line boundary shows agent_end_seen: false.
# primary_cost_usd covers the primary agent. subagent_cost_usd adds direct subagents that returned inline
# (async off before omp 19.4.10, or an agent with `blocking: true`); nested and background subagents and
# the advisor report their spend elsewhere.
def text_of: [.content[]? | select(.type == "text") | .text // ""] | add // "";
def assistant: select(.type == "message_end" and .message.role? == "assistant") | .message;
# What a user sees as a message's answer: its text blocks, plus thinking blocks marked `narration`, which
# omp's text mode shows as answer text (pi-ai `presentNarrationAsAnswer`). Other thinking stays out.
def answer_text: [.content[]? | if .type == "text" then .text // ""
  elif .type == "thinking" and .narration == true then .thinking // "" else empty end | select(length > 0)] | join("\n");
# An answer message: the model ended its turn normally (`stop`, not `pause_turn`) with no tool call left to
# run and with answer text. A run can hold several (an answer, then a short addendum), and all of them are
# the answer; text from an `aborted`, `length`, or `error` attempt that a retry replaced is not.
def answer_message: .stopReason == "stop" and (.stopDetails.type? != "pause_turn")
  and ([.content[]? | select(.type == "toolCall")] | length) == 0 and (answer_text | length) > 0;
# Best-effort targets of a write/edit/ast_edit call: `path`, `paths` (may be globs or directories),
# or the file headers inside a patch-style `input`: sloppy `@@:open path` (the default edit mode since
# omp 19.5.0), hashline `[path#TAG]`, apply_patch `*** ... File: path`. Sloppy replacement text is literal,
# so an input with `@@:open` headers is read for those alone; the other dialects are the fallback.
def write_targets:
  if .args.path? then .args.path
  elif .args.paths? then .args.paths[]
  elif (.args.input? | type) == "string" then
    (.args.input as $in
      | [$in | scan("(?m)^@@:open[ \\t]+([^\\n]*[^\\s])") | .[0]] as $sloppy
      | (if ($sloppy | length) > 0 then $sloppy
         else [$in | scan("(?m)^\\[([^#\\]\\n]+)#"), scan("(?m)^\\*\\*\\* (?:Add|Update|Delete) File: ([^\\n]+)") | .[0]] end)
      | if length > 0 then .[] else "?" end)
  else "?" end;
# Background jobs a tool result started: a call still running after the foreground window (`details.async`,
# state `running`: task subagents, one per ID in `jobIds` when one call started several, or a bash or eval
# call moved to the background), and shell jobs a bash command left running with `cmd &`
# (`details.backgroundJobs`, omp 19.4.10 and later). A job ID seen twice counts once.
def started_jobs:
  [(.result.details.async? | objects | select(.state == "running") | (.type // "?") as $type
     | (if (.jobIds | type) == "array" and (.jobIds | length) > 0 then .jobIds[] else .jobId end)
     | {id: ., type: $type}),
   (.result.details.backgroundJobs? | arrays | .[] | objects | {id, type: "bash"})][];
[.[] | objects | select((.type | type) == "string")] as $events
| [$events[] | select(.type == "tool_execution_end" and .isError == true) | .toolCallId] as $failed
| [$events[] | assistant] as $msgs
| [$msgs[] | select(answer_message) | answer_text] as $answers
# The JSON stream brackets every model loop with agent_start and agent_end; `isTerminal: false` marks a loop
# the run continues after (a retry, a reminder, a background job's result). Print mode with
# `async.printWake: false` and no --wait-async exits on such an end and cancels the jobs it awaited
# (`awaitingAsyncWork`); a stream cut off while waiting ends the same way. So the last loop's agent_end
# must be terminal, and the final message is the last loop's. A stream without the flag is treated as terminal.
| ([$events | to_entries[] | select(.value.type == "agent_start") | .key] | last // -1) as $last_start
| ([$events[($last_start + 1):][] | select(.type == "agent_end")] | last) as $last_end
| ($last_end != null and $last_end.isTerminal != false) as $agent_end_seen
| ([$events[($last_start + 1):][] | assistant] | last) as $final
| ($final // {} | answer_text) as $final_text
| ([$events[] | select(.type == "tool_execution_end") | started_jobs]
    | [(map(select(.id != null)) | unique_by(.id) | .[]), (.[] | select(.id == null))]) as $jobs
| if $ARGS.named.output == "answer" then
    # Every answer message, in order; with none (a run cut off mid-tool), the last message's text.
    (if ($answers | length) > 0 then $answers | join("\n\n") else ($msgs | last // {} | answer_text) end)
  else {
    is_event_stream: any($events[]; .type == "agent_start"),
    session_id: ([$events[] | select(.type == "session") | .id] | first),
    models: ($msgs | map("\(.provider)/\(.model)") | unique),
    final_model: (if $final == null then null else "\($final.provider)/\($final.model)" end),
    assistant_messages: ($msgs | length),
    agent_end_seen: $agent_end_seen,
    final_stop_reason: $final.stopReason,
    final_error: $final.errorMessage,
    final_text_chars: ($final_text | length),
    answer_messages: ($answers | length),
    tool_calls: ([$events[] | select(.type == "tool_execution_start") | .toolName]
      | group_by(.) | map({key: .[0], value: length}) | from_entries),
    tool_errors: [$events[] | select(.type == "tool_execution_end" and .isError == true)
      | {tool: .toolName, error: ((.result | if type == "object" then text_of else tostring end) | .[0:200])}],
    write_targets: ([$events[] | select(.type == "tool_execution_start")
      | select(.toolName == "write" or .toolName == "edit" or .toolName == "ast_edit")
      | select(.toolCallId as $id | $failed | index($id) | not)
      | write_targets] | unique),
    subagent_tasks: ([$events[] | select(.type == "tool_execution_start" and .toolName == "task")] | length),
    # Background jobs (started_jobs). Print mode with `async.printWake: false` and no --wait-async cancels
    # jobs still running when the primary turn ends, and a `cmd &` job marked `observeOnly` is never waited
    # for, so a nonzero count means checking that their results arrived.
    background_jobs: ($jobs | length),
    background_job_types: ($jobs | map(.type) | group_by(.) | map({key: .[0], value: length}) | from_entries),
    subagent_cost_usd: ([$events[] | select(.type == "tool_execution_end" and .toolName == "task")
      | .result.details.results[]? | .usage.cost.total // 0] | add // 0),
    subagent_failures: ([$events[] | select(.type == "tool_execution_end" and .toolName == "task")
      | .result.details.results[]? | select(.aborted == true or ((.exitCode // 0) != 0))] | length),
    retries_or_fallbacks: [$events[] | select(.type | test("^(auto_retry|retry_fallback|auto_compaction)")) | .type],
    tokens: ($msgs | map(.usage.totalTokens // 0) | add // 0),
    primary_cost_usd: ($msgs | map(.usage.cost.total // 0) | add // 0),
    looks_complete: ($agent_end_seen
      and $final != null
      and $final.stopReason == "stop"
      and ($final.stopDetails.type? != "pause_turn")
      and ([$final.content[]? | select(.type == "toolCall")] | length) == 0
      and ($final_text | length) > 0)
  }
  end
