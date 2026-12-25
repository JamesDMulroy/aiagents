# Owned worker scopes

Decision: adopt structured task ownership in the existing queue and process launchers. Do not rewrite the harness around a new asynchronous library. Scheduling, claiming, retrying, and refilling remain deterministic code. A model performs an assigned piece or review; it does not keep the scheduler alive.

Each supervisor owns its slots; each slot owns a gate invocation; each invocation owns its worker, check, and descendant processes. A scope may finish only after its children finish or have been canceled and reaped. A durable scheduler may own a supervisor across a coordinator disconnect, but its launch record must identify its purpose, lifecycle owner, and graceful stop procedure. Such a handoff is explicit, never an orphan.

The Windows GUI broker in bin/hidden-worker.pyw already creates a kill-on-close Job Object, assigns its own newly created suspended child before resuming it, waits for the child, then waits for the job's active-process-zero event. It retains stdout, stderr, and a launch/finish receipt. Preserve this ownership model and silent outer/child launch behavior. Never suspend or interfere with an unrelated process. The queue still needs uniform use of this boundary and exact process identity during recovery; the broker alone does not establish fleet-wide correctness.

Graceful stop stops new claims, lets the current piece/check/review reach a recorded boundary, releases its owned lease, then reaps the scope. Explicit cancellation first preserves the claimed record, immutable attempt logs, and any checkpoint. A forced stop cannot produce a passing result. Recovery distinguishes a dead owner from a reused PID using host, process start identity, and launch token; it reconciles a running claim exactly once. Silence or elapsed time alone is not evidence that an owner is dead.

Child errors reach the owning scope with exit status and complete diagnostic artifacts. The retry operation retains the previous attempt and reviewer note and resumes the same compatible worker session. Account changes cannot reuse another account's session. Failure in one piece must leave unrelated eligible work runnable. A missing session, ambiguous claim, or unsafe cleanup is an explicit held/error state, never fabricated completion.

Concurrency comes from operator-configured capacity for each execution location and measured or externally required limits. Count live reservations across starting, production, checking, and review stages; an empty running folder during an inline review does not mean a free slot. Claim atomically, never duplicate work, and apply queueing/backpressure rather than dropping records or inventing arbitrary resource limits. Gate kill switches retain their independently defined safety purpose and do not justify product limits.

Implementation sequence, each with a behavioral test written before its fix:

1. Finish same-session feedback and hidden child execution in Get-PieceResumeSession, Invoke-QueueGateProcess, and Invoke-Piece (bin/queue.ps1; tests/test_queue_resume_feedback.py). Verify normal completion, account change, missing session, rejected custom retries, startup failure, stream failures, and owned-tree cleanup. Passing normal-path tests are not evidence for every failure path.
2. Extend Set-SlotState and Get-Signal with durable launch identity and recovery tests. Simulate a reused PID, foreign host, live quiet worker, dead owner, and concurrent recovery. Preserve every record and immutable attempt log.
3. Unify work, QC, and OnPass child launches through owned silent scopes. Exercise cancellation during each stage and confirm no descendant survives its scope, complete errors reach the parent, and no failed stage advances acceptance.
4. Add generic supervisor settings and a durable launch receipt. Prove configured reservations fill in one pass, duplicate supervisors cannot oversubscribe, and an exited slot is replaced without duplicate claims. Host/account/path choices belong in local settings, not public defaults.
5. Integrate a cleanup checkpoint after the configured number of completed pieces across configured locations. Preserve evidence and checkpoints; stop/delete only verified task-owned resources no longer needed. A cleanup failure is visible and does not silently erase work.

Acceptance requires real lifecycle tests, independent review, published source with independently read remote-head equality, and an observed production-to-review-to-publication run with automatic subsequent claims. This decision does not mark those implementation gates complete. Keep cancellation, publication, deployment, and live verification as separate recorded transitions.


## Windows queue commands

Each invocation of a queue gate, piece worker or check runs under a hidden
broker which joins a separate Windows job before spawning the command.
The broker checks its caller by handle and creation time. The job closes
when the command completes, the caller exits, or the broker is terminated.
This boundary covers work started by the updated harness.

Use `queue.ps1 stop -Queue Q -Slot S` to drain the slot. Add `-Cancel`
to interrupt an active producer and retain its log and held record.
A fresh slot process loads updated queue code. Previously started shells
retain their own modules. Never terminate a session to refresh them.

An optional local AIAgents/worker-policy.json with
`{"allowed":["cf","cj"]}` limits worker aliases for slots and piece launches.
It applies to explicitly pinned pieces too. The normal routing table still
selects models. Check diagnostics are stored locally under AIAgents/checks.

Use `python bin/install-worker-policy.py` from the checked-out release to install the Codex-only policy. A conflicting local policy stops installation.

## Claim ownership during recovery

The worker holds an exclusive handle on the slot lease for its entire run.
The lease file can remain after exit. Only the open handle reserves the slot.
A second worker cannot replace an unresolved receipt. Run the queue watcher
to reconcile a dead worker before restarting that slot.

The watcher rechecks the receipt under the same lease and compares the
claim's slot, host, process ID, start time and launch token before it puts
anything back into pending. No process is stopped by queue recovery.
Older running records may have no claim identity. If evidence is missing
or inconsistent, inspect the ownership-uncertain signal and the attempt
logs. The running record and its lock stay intact. The orphan grace period
controls when an unclaimed record is reported.

## Check diagnostics

A command check drains stdout and stderr concurrently to local files. The
piece ledger records workerExitCode and checkExitCode separately. A check
that never starts has no check exit code. On timeout the result records
check-timeout and the check code reflects process termination.

checkLog points to the complete byte stream. Read checkStdoutBytes first,
skip one platform newline and read checkStderrBytes next. Only the last
15 nonempty lines from the last 16 KiB are available to the console and
retry brief. Logs may contain sensitive output. Keep them local. A hard
interruption before the streams are combined may leave a sibling
.stderr.partial file. Preserve it for investigation.

### Windows command completion

The broker waits on the caller and command handles. It starts the command suspended,
assigns it to a nested job before resume, and checks for zero active processes before
returning the command exit code. The outer kill-on-close job covers broker cancellation.
Exit 125 is reserved for ownership or broker failures, including a drain timeout.
A worker returning 125 yields error (4) even with a passing check or a reached cap.
