# Efficiency Numbers

## Purpose

The regular efficiency review uses five numbers to show whether work is being coordinated well, whether workers are producing usable results, and whether review is improving the toolkit. Record the numbers for the same review period and keep the source evidence so another operator can reproduce them.

## The five numbers

1. **Orchestration share** is the tokens used by the lead session divided by the tokens used by building workers. The target is under 1 percent. This shows how much work is spent coordinating compared with building.
2. **Pass rate per worker account** is the share of production runs that pass for each worker account. The target is 95 percent.
3. **Review pass rate per worker account** is the share of review runs that pass for each worker account. The target is 95 percent. Keep this separate from production runs so review work does not hide production failures.
4. **Free-model pieces run and passed** records how many pieces were run by the local free model and how many of those passed. Report both counts, not only the percentage.
5. **Reviewer questions asked and answered** records how many questions were sent to the outside reviewer and how many received an answer. Report both counts so unanswered questions remain visible.

## Where each number comes from

Get orchestration share from `bin/token-report.ps1 -Since 3h -By agent,model,effort,role`. Sum the lead-session totals separately from the building-worker totals, then divide the former by the latter. Do not treat the ALL row as either role or count it again in either sum. Keep missing or unknown roles separate (missing labels display as `-`); do not infer which team did the work. If building-worker tokens are absent or zero, record the share as not measurable and state why rather than estimating. For example, otherwise identical fixture rows with 17 lead tokens and 200 builder tokens are combined as 217 without role grouping. With role grouping the totals stay separate and yield 17/200 = 8.5%.

Get the two pass rates from the pieces ledger, `pieces.jsonl`. Count production runs and review runs separately. A review run is one whose file list is `VERDICT.txt`; all other relevant piece runs belong to the production count. A run passes when its `result` field is `pass`. For each worker account, divide passing runs by total runs in that category.

Use the piece records to count runs and passes for the local free model. Use the review exchange log to count questions sent to and answered by the outside reviewer. Keep the period and account labels with every total.

## What a review must ship

Every review must inspect the failed runs' own logs and identify the largest cause of failure. It must then ship one fix in toolkit code or settings that addresses that cause. Finally, append one line to the efficiency log with the five numbers, the evidence period, the largest cause, and the shipped fix. If a number cannot be measured, record that fact and the missing evidence instead of estimating it.
