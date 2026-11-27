# Routing work across AI agents

How an orchestrating agent (or you) should decide which AI does a piece of work, and how to hand it over. Everything here is a convention the toolkit supports, not something it forces.

## 1. Check quota first, every time you assign work

```powershell
aiagents usage -json                                   # Claude and Codex accounts, per pool
pwsh -NoProfile -File .\bin\opencode-usage.ps1 -Json   # OpenCode Go plan (5h, weekly, monthly)
```

Pick within a tier by remaining quota. When a tier is used up, move **up** a tier, never down to a model that cannot do the job. `piece.ps1` repeats this check and refuses a worker whose pool is at 98% or more (95% for OpenCode), naming the account's `fallback`.

## 2. Pick the model for the job, not the smartest one

| Job | Good fit |
| --- | --- |
| A single function, a fix, a unit test | A mid-size coding model (an OpenCode coder, Codex, Claude Sonnet) |
| Boilerplate, docs, UI markup | The cheapest fast model you have |
| Reading, validation, "does this diff match the brief?" | A small model (for example Claude Haiku) |
| Research across many files | A mid-size model with a large context |
| Design, integration, security review | Your strongest model, run by the lead, not delegated |

Step up a tier only after two failures on the same piece.

## 3. Split the job yourself

The lead designs the change and splits it into pieces: one function, one file or one test each. Write the test first. Never hand a worker "the whole feature". The lead integrates the pieces, builds once, runs the tests and merges.

## 4. Hand over each piece through the gate

```powershell
pwsh -NoProfile -File .\bin\piece.ps1 -To <opencode|account alias> [-Model <m>] `
     -Dir <repo> -Files <1-3 files> -Check "<test command>" -BriefFile <brief.md>
```

- More than 3 files, a brief over 4000 characters, or no `-Check` is refused: split it.
- A stop at a step, token or time cap means the piece was too big: split it, do not raise the cap.
- On a failure, continue the same piece with `-Session <id>` and a pointed message instead of fixing the worker's code by hand.
- `%LOCALAPPDATA%\AIAgents\pieces.jsonl` records every piece (worker, model, tokens, seconds, result) so you can see which models earn their cost.

- With more than a few pieces, do not hand them over one by one: put them all in `bin/queue.ps1` and start one `work` loop per worker slot. A slot then starts its next piece the moment one ends, and you review `done` pieces (`accept` or `reject -Note`) as they arrive.

## 5. Brief a worker well

A good brief, for a gated worker or a native subagent, has:

- **Files:** the exact 1-3 files it may create or edit (or "none - read-only").
- **Done when:** the one check that proves the piece.
- The interface to implement (signature, inputs, outputs, error cases), and the names of any file it must read.
- What it must not do: no repository tours, no builds or installs, no commits, no visible windows, never stop a process it did not start.

Keep it under about 6000 characters. `bin/piece_guard.py` can enforce the `Files:` and `Done when:` lines for native subagents.

## 6. Clean up

After every batch, stop what you and your workers started (exact PIDs only, never by name), then run `aiagents reap`. Use `aiagents reap -helpers` to also end orphaned helper processes you own whose agent has exited.

## Effort per job

Name the reasoning effort as well as the model: low for reading and checks, medium for ordinary code, high only for design and integration. `piece.ps1 -Effort minimal|low|medium|high|xhigh` passes it to a Codex worker as `model_reasoning_effort`. A piece whose check passes but whose `-Files` are byte-for-byte unchanged is reported as `no-change` (exit 1), because a check that passed without the worker touching anything proves nothing.
