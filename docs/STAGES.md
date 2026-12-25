# Workflow stages

The stages are performed in this order: Production, QC, Push, Verify. A piece
is done only after all four stages have completed.

## 1. Production

The assigned worker may run Production. It creates the requested scoped change
and writes the production evidence, including the resulting artifact or diff.

## 2. QC

The gate or its authorized checker may run QC. It writes the check result and,
when applicable, the task-owned `receipt.json` evidence for the completed run.

## 3. Push

The lead or authorized integrator may run Push after QC passes. It writes the
push result and preserves the pushed artifact or revision as workflow evidence.

## 4. Verify

The lead or authorized verifier may run Verify after Push. It writes the final
verification evidence, including the observed result of the required check.

No stage may be treated as complete from elapsed time or a partial return; the
stage's receipt or evidence must exist. The piece is complete only when
Production, QC, Push, and Verify have all completed successfully.
