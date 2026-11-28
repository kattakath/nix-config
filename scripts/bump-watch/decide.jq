# Pure decision: the GraphQL read in, {state, number, msg} out. No I/O.
#   state: merged | closed | inflight | stuck | none
# The msg carries no age or timestamp, so the same situation yields the same text and
# the issue-keeper comments only when the situation changes (it dedupes on the body).
# Args: $now (epoch seconds), $stale (seconds).
.data.repository.pullRequests.nodes
| map(select(.isCrossRepository == false))
| if length == 0 then
    { state: "none", number: null, msg: "no update-flake-lock PR found" }
  else
    .[0] as $p
    | ($p.createdAt | fromdateiso8601) as $born
    | ($p.timelineItems.nodes | map(select(.__typename == "RemovedFromMergeQueueEvent")) | last) as $removed
    | ($p.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $rollup
    | if $p.state == "MERGED" then
        { state: "merged", number: $p.number, msg: "#\($p.number) merged" }
      elif $p.state == "CLOSED" then
        { state: "closed", number: $p.number, msg: "#\($p.number) was closed unmerged" }
      else
        [
          (if ($p.isInMergeQueue | not) and $p.autoMergeRequest == null and $removed != null
           then "ejected from the merge queue (\($removed.reason // "no reason given")) and not re-armed"
           else empty end),
          # Red counts only OUT of the queue: #1137's head rollup stayed FAILURE through the
          # queue run that merged it, so a queued PR with a red head is still in flight.
          (if ($p.isInMergeQueue | not) and ($rollup == "FAILURE" or $rollup == "ERROR")
           then "its checks are red" else empty end),
          (if ($p.isInMergeQueue | not) and ($now - $born) > $stale
           then "open more than \($stale / 3600 | floor) h and not in the merge queue"
           else empty end)
        ] as $why
        | if ($why | length) == 0 then
            { state: "inflight", number: $p.number, msg: "#\($p.number) is in flight" }
          else
            { state: "stuck", number: $p.number, msg: "#\($p.number) \($p.url): \($why | join("; "))." }
          end
      end
  end
