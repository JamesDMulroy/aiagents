# Central queue

This page describes a target, not finished code. The target is one central queue for work that is run on several machines. Every machine that runs work takes it from one queue. Work is handed out in list order, no slot waits while work is ready, and one person at one machine can see and steer everything.

## Purpose

The queue gives every list item one ordered path through its work. It makes ready work visible to free slots and keeps the state of that work in one place. A person at the control machine can see the same state for all machines and steer the work from there.

The queue is about handing out work and recording its progress. It does not make a model responsible for claiming work. Claiming is done by a plain program so that the order and lease rules stay the same for every worker.

## One control machine

The queue lives on one machine called the control machine. The other machines run only a small slot program. Adding work, holding work, releasing work, and reading the state are done on the control machine alone.

The address of the control machine and the number of slots per machine come from the settings file. A machine can therefore have its configured number of slots without keeping a separate queue. The control machine is the single place where the shared state is changed or read.

## Stage rows

Every piece of work for a list item is represented by four rows, one for each stage: production, qc, push, and verify. A row contains the list item, the piece, the stage, the kind of work, the files, the check command, the brief, and the worker, model, and effort that must do it.

A stage row becomes ready only when the row before it has passed. Rows are ordered by the position of their item in the list. The closing rows of an item, which are qc, push, and verify, come before production rows of a later item. This keeps an item moving through its stages while later production waits for the required closing work.

The four rows are made from one list entry. Each row carries the information needed by its stage, so a slot can ask for work without inventing a route or a check. The row remains tied to its item and piece for the whole path.

## Claim and lease

A free slot asks for the next ready row that its machine can run. The queue marks the row with the slot name and a lease that ends after a set time. The slot sends a heartbeat while it works. Each heartbeat extends the lease.

When a lease runs out, the row becomes ready again and the attempt counts as lost. The next eligible slot can claim it. The claim operation is a plain program operation; no model takes part in claiming. The slot name and lease make the current holder visible in the state.

## Routing

The worker, model, and effort of a row are filled in when the row is made. `bin/stage-route.ps1` reads the table `stageRoutes` in the settings file and chooses the route for that stage.

The qc row never goes to the worker that did production. The route uses the `-Not` parameter for that exclusion. If a worker has no quota, the route is skipped with `-Out`, and the next route in the table is taken. The selected values are stored on the row before a slot claims it.

## Failure

A failed row is retried with the note from the check or from the reviewer. It is retried at most a set number of times. After that, it is held and shown first in the state report. A held row needs attention before it can continue.

A failed push or verify sends the piece back to production with the reason. Nothing later in the same item starts while a row of that item is held. This keeps a later stage from hiding the reason that stopped the item and keeps the item’s order visible in the state report.

## What is not built yet

Today the queue is one folder per machine, and three machines are fed in three different ways. That is the current arrangement, not the target described above.

Still to build are the shared store on the control machine, the claim call with its lease and heartbeat, the slot program for the other machines, and the making of the four stage rows from one list entry. Until those parts exist, this page describes the design and its rules rather than a working shared queue.
