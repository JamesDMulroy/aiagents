# Scoped ownership for worker lifetimes

## Decision

Adopt structured-concurrency semantics in the existing queue and gate. Keep the PowerShell and Python implementation; adding an asynchronous framework is not necessary to obtain ownership, cancellation, error propagation, and bounded concurrency.

A piece scope owns its worker, test process, and temporary transport children. The scope waits for those children and reports their failures. Cancellation requests graceful exit before terminating only a positively identified owned scope. Identity includes the host, piece and attempt IDs, and PID plus process start identity; a process name or elapsed time is never ownership evidence.

A supervisor owns its configured slots. An ordinary piece failure is recorded without cancelling unrelated work. A supervisor integrity failure stops new admission and preserves pending/running records for reconciliation. Recovery distinguishes a surviving owned child, a reused PID, an acknowledged remote transfer, and an uncertain transfer; uncertainty preserves the work and does not authorize duplicate execution.

Repository ownership and slot ownership must be coordinated. Repository aliases resolve to one canonical lock identity. A remote transfer must establish its durable claim and validated acknowledgement before ownership changes. Queue backlog remains lossless under backpressure. Capacity and timeout policy come from caller configuration and recorded owner or measured requirements, not public machine-specific defaults.

Production, independent QC, publication, and applicable live verification remain separate stages. A passing test does not authorize publication; QC binds exact reviewed bytes, and publication records the commit and independently read remote head. Child cleanup cannot manufacture a completed task marker.

## Small implementation pieces

These are follow-on contracts, not claims that the design is already enforced. Each behavior starts with a focused test, then a separate implementation piece, then independent QC. Existing passing implementations are reused.

| Piece | Exact scope | Acceptance check |
|---|---|---|
| Repository identity | Extend tests/test_repository_lease.py first; any evidenced fix is confined to Get-RepositoryLeasePath in bin/repository-lease.ps1. | Alias paths to one worktree contend on one lease; distinct worktrees remain independent; no ownership is stolen. Run python -m pytest tests/test_repository_lease.py. |
| Session ownership | Extend tests/test_session_lease_global.py first; any evidenced fix is confined to Enter-SessionLease/Exit-SessionLease in bin/session-lease.ps1. | Concurrent acquisition cannot duplicate a session; stale PID reuse does not authorize termination; release preserves another owner's claim. Run python -m pytest tests/test_session_lease_global.py. |
| Gate child lifetime | Add tests/test_piece_scope_lifetime.py; lead-owned security work in bin/piece.ps1 follows the failing fixture. | An owned worker creates an owned child plus a separately owned sentinel. Scope completion/cancellation reaps only its child, preserves the sentinel, and retains result/error evidence. Test must use hidden process launches and exact tracked identities. |
| Remote ownership transfer | Extend tests/test_admission_delivery.py first; a proven defect is fixed only in deliver in bin/admission-delivery.py. | Lost transport acknowledgement retains intent, prevents duplicate admission, and requires explicit reconciliation; confirmed retry uses the bound response. Run python -m pytest tests/test_admission_delivery.py. |
| Server lifetime contract | First produce a private source-grounded inventory of the installed server gate and service/cgroup ownership; no guessed production API or copied private configuration. | Record exact launch, child identity, cancellation, exit collection and recovery interfaces. Lead approves that inventory before naming the implementation file and writing a scope-lifetime fixture. This piece stays held until those interfaces are established. |

The lead retains security decisions, integration, publication, and real-host verification. Worker model, effort, quota fallbacks, and same-session repair policy belong to the private execution packet. Independent QC uses a separate reviewer session. A stopped or failed piece preserves its work; it is split or repaired rather than bypassing the gate.

## Rollout and limits

Roll out one tested boundary at a time. Keep existing queue records and completed evidence readable during the transition. Verify Windows ownership using hidden processes and server ownership within a dedicated task-owned scope. Never restart an unrelated service to test cancellation. Completion of this decision does not claim those follow-on changes or fleet-wide enforcement are complete.
