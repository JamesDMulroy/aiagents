# AI routing: which AI to use, and how to call it

Five AIs are available on this PC: **cc, cf, cj, jimmy, oc**.

**The piece rule (owner, repeated many times, enforced since 2026-11-14).** The lead splits the job and hands out SMALL pieces: one function, one file or one test, with a check the lead wrote first. Never the whole job, never an "item end to end", on any account (oc, cj, cf or a Claude subagent). Workers run through `bin\piece.ps1` (section 3), which refuses big pieces and stops runaway runs. The lead integrates, builds, tests and merges.

How to choose a worker is in section 2: job type picks the tier, then quota picks within the tier. Check quota (section 1) every time you assign work.

## 1. Check quota first (every time you assign work)

**cc, cf and cj.** Use the AIAgents usage readout:

```powershell
Import-Module <toolkit>\AIAgents.psd1 -DisableNameChecking; aiagents usage -json
```

`<toolkit>` is the folder where this repository is checked out.

On the web: Claude https://claude.ai/settings/usage · Codex https://chatgpt.com/codex/settings/usage

**oc (OpenCode Go Plus).** This shows the live plan usage: percent used and reset time for the 5-hour, weekly and monthly windows (plus local tokens per model):

```powershell
pwsh -NoProfile -File <toolkit>\bin\oc-run.ps1 -Usage
```

Add `-Json` for machine-readable output. In a profile shell, `oc-usage` does the same. It reads `https://opencode.ai/inference/go/v1/usage` with the key from the `OPENCODE_API_KEY` environment variable or the file named by the `opencodeKeyFile` setting. Console: https://opencode.ai/console/go · limits: https://opencode.ai/docs/console/go/#usage-limits.

**jimmy.** Nothing to check: it's free and unlimited.

**OpenCode Go limits are ONE pool for the whole plan, not per model** (verified 2026-11-14: every model returns the same numbers).
- The plan costs $40/mo. Usage is metered at each model's API price, so cheap models stretch the pool further and expensive ones drain it faster.
- The $/mo figure in `oc-run.ps1 -List` is roughly what the whole pool buys if spent on that one model alone. It is not a separate allowance.
- Windows: 20% of the month per 5 hours, 50% per week, 100% per month. When a window is used up, every model is blocked (HTTP 429 `GoUsageLimitError`) until it resets. Switching models does not help: move up a tier to cf or cj.
- Agent runs re-read their context on every step, which burns the pool fast. 2026-11-13/14 used the weekly cap (half the month) in about a day. Keep oc pieces small and sessions short.

## 2. The five AIs

| Name | What it is | Best for | Never for |
|---|---|---|---|
| **cc** | Claude, Max 20x (your Claude Max account). Opus/Sonnet/Fable, plus Mythos and CVE | The lead/orchestrator: design, integration, builds, merges. **All security work, on Mythos or Opus only, never Fable** | Bulk code a cheaper AI can write |
| **cf** | Codex, ChatGPT Plus (your ChatGPT Plus account) | Pieces that need more reasoning than oc, on the cheapest model that works (gpt-reserve or luna) | Whole jobs, security sign-off |
| **cj** | Codex, ChatGPT Pro Lite (gmail) | The same as cf when cf is maxed. Larger quota | Whole jobs, security sign-off |
| **jimmy** | Free Llama 3.1 8B on a Cloudflare Worker | UI/HTML/CSS, test tables, fixtures, docs, simple CRUD glue code. **Hold a conversation with it:** send failures back in the same thread | Parsing or algorithmic logic, anything that needs repo context, security |
| **oc** | OpenCode Go Plus, $40/mo: Kimi, GLM, MiniMax, Qwen, Gemini, Grok, GPT-6 Luna, Haiku and more | Small, fully specified coding pieces (one function, one file or one test) run as an agent that executes its own tests. It took the parsing functions Jimmy failed and passed all 3 first time | Security, client secrets, release builds/deploys/merges (those stay with the lead) |

How to choose, in this order:
1. **Job type picks the tier.**
   - UI and glue code go to **jimmy**.
   - Function bodies and logic go to **oc**.
   - Pieces that need more reasoning, or failed twice on oc, go to **cf** or **cj**. They are still pieces: same gate, same caps.
   - Codex (cf/cj) pieces run in a sandbox without network or ssh: give them code and doc pieces in a local repo. Jobs that must reach a server, a live site, or the web (deploy checks, browser QC, research) go to OpenCode on the server's AI slice, a lead-run script, or a Claude worker; never a Codex piece.
   - Codex pieces sometimes end without saving their edits (result no-change, or a failed check with an empty diff), especially inside git worktrees. Don't start a new piece: continue the SAME session (-Session <id>) with one line: 'Your edits didn't land; write the files now and read them back.' Never give Codex pieces in a git worktree; use a normal clone.
   - Design, integration, verification and security go to **cc**.
2. **Quota picks within a tier.** Among the AIs that can do the job, use the one with the most quota left; on a tie, use the one that resets soonest.
    - For cf and cj, use cf first, then cj.
   - For oc, check `oc-run.ps1 -Usage` first. If the weekly or 5-hour window is at or near 100%, oc is out: move up a tier.
   - **Queue fall-through.** See "Slots never idle" below.
   - For oc logic pieces, prefer the cheap coders, which stretch the shared pool furthest: kimi, glm, minimax, qwen, hy4 and longcat.
   - Use kimi-pro, glm53 or qwen-max only after a piece has failed twice on a cheap coder. They drain the pool several times faster.
3. **If a tier is exhausted, move up a tier, not down.** Never send logic to jimmy because oc is capped; send it to cf or cj instead.
4. **Reset credits (owner rule, 2026-11-20).** Without the owner's explicit permission, never spend a reset credit on any account (cc, cf, cj, oc) that resets by itself within 24 hours, and never on **cj** unless its automatic reset is at least 60 hours away. Ask first: `pwsh -NoProfile -File <AIAgents folder>\bin\reset-check.ps1 -To <cc|cf|cj|oc>` (exit 1 = not allowed). The older conditions still hold: gpt-reserve used up first, and the weekly limit confirmed, never a 5-hour or daily one. When an account is out, move to another one or wait.

### Slots never idle

- **Chain.** A queue slot skips a worker that is in `workers-out.txt` or refused for quota, and never waits for it. Order: cf, cj, oc, oc free models (only those named in `ocFreeModels` in `%LOCALAPPDATA%AIAgentsnfig.json`; none configured, tier skipped), jimmy, claude haiku, claude sonnet. Free models and jimmy are never used for a client-confidential piece. Per queue: `<queue>allback.json` `{"chain":[...]}`. Per piece: a `fallback` list, or `fallback: none` to pin it. A worker outside the chain stays where it is. Each switch is recorded (original, actual, reason) in the piece `substitutions`, its history and a `substituted` event. Stepping to a bigger model still happens only after two failures (escalate).
- **All out.** When every worker in the chain is out, the piece goes back to pending untouched: no attempt counted, never held or failed. A `no-change` in under 60 s from a worker listed out counts as quota-out too. The slot waits for the quota reset or a change to `workers-out.txt`, and does not spin.
- **Refill.** With `-Backlog <file>` (or `backlog` in `<queue>
efill.json`), `watch` starts ONE cheap hidden refill sub-orchestrator through the same chain when the queue runs low. Its command line carries `keepalive`, its exact PID is kept in `refill.json`, there is never a second one, and a start happens at most once per 15 minutes. With no backlog nothing changes.

The orchestrator alone compiles, tests and merges (see `~/.claude/CLAUDE.md`).

## 3. How to call each AI headless: through the piece gate

Headless coding runs use `piece.ps1`.

Every coding piece for **oc, cj or cf** goes through one script. The gate also takes **cc** (Claude Code on the Claude account configured with alias `cc` in the accounts settings; Sonnet or Haiku only). When an AI (Claude, Codex or OpenCode, or a worker the gate started) tries to start a worker any other way, it is refused at several layers:
- **PATH shims** (`<toolkit>\shims`, ahead of npm on PATH) for `codex`, `claude` and `opencode`: `codex exec`, `claude -p` and `opencode run` with an AI ancestor are refused. That covers Codex orchestrators and scripts too.
- **Launchers:** `codex-launch.ps1` (cj/cf) runs the same check. `oc-run.ps1 -Prompt` refuses.
- **Claude hook:** `~/.claude/hooks/piece-guard.ps1` (shell commands and subagents).
- **Codex hook:** `bin\piece_guard.py` under pythonw, which opens no window. It is enabled, but Codex 0.161 `exec` did not call it in testing; the shims are the real Codex enforcement.
- **Nested workers:** the gate approves only its own launch (PIECE_GATE = the gate's PID), so a worker cannot start workers.
People typing `codex`, `cc` or `oc` in a terminal are not affected.

```powershell
pwsh -NoProfile -File <toolkit>\bin\piece.ps1 -To oc -Model kimi -Dir C:\repo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" -BriefFile C:\repo\.tmp\slug.md
```

```powershell
pwsh -NoProfile -File <toolkit>\bin\piece.ps1 -To cj -Dir C:\repo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" -BriefFile C:\repo\.tmp\slug.md
```

```powershell
pwsh -NoProfile -File <toolkit>\bin\piece.ps1 -To cf -Model haiku -Dir C:\repo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" -BriefFile C:\repo\.tmp\slug.md
```

What the gate enforces:
- **Size.** 1 to 12 `-Files`, comma-separated (`-Files a.py,b.py`; a space-separated second file is an error), the only files the worker may touch, a brief of at most 12000 characters, and a `-Check` command (`-Doc` for prose only). Anything bigger is refused: split it.
- **Caps.** `-MaxSteps` (default 15, or 60 for cf and cj unless explicitly set, max 90), `-Budget` tokens (default 4M, max 8M), `-TimeoutMin` (default 60, max 90). When one is hit the run is stopped (exit 3). That means the piece was too big or badly briefed: split it or sharpen the brief. Don't raise the cap.
- **Quota.** It refuses a worker whose plan is used up and names the next tier (exit 2).
- **Scope.** The worker gets a header: only these files, no repo tours, no builds or deploys, run the check, stop.
- **Verification.** The gate runs `-Check` itself afterwards (exit 0 pass, 1 fail), and reports edits outside `-Files`.
- **Ledger.** Every piece is logged to `%LOCALAPPDATA%\AIAgents\pieces.jsonl` (worker, model, steps, tokens, result).
- **Conversation.** On a failure, continue the same piece with `-Session <id>` (printed on the last line) and a short pointed brief. Don't hand-fix the worker's code.
- **Defaults.** oc uses kimi, cj and cf use gpt-reserve at medium effort (low for docs/boilerplate; high only after a failure). Codex pieces use the same effort tiers as Luna. Prefer gpt-reserve first while its pool lasts, then gpt-6-luna. Pass `-Model` and `-Effort` to choose explicitly.
- Verified 2026-11-14 on a one-file piece: oc 5 steps/40K tokens, cj 2 steps/62K. Before the gate, whole-job oc runs used 2 to 26M tokens each.
- **The gate calls opencode.exe directly.** npm's `opencode.cmd` cut every argument at the first line break, so until 2026-11-14 multi-line oc briefs reached the worker as their first line only.

Other commands:

```powershell
pwsh -NoProfile -File <toolkit>\bin\oc-run.ps1 -Usage
```

```powershell
pwsh -NoProfile -File <toolkit>\bin\oc-run.ps1 -List
```

```powershell
python <jimmyDispatcher: path set in config.json> tasks.json out_root
```

- jimmy is free and conversation mode is the default (needs JIMMY_API_KEY from the file named by the `jimmyKeyFile` setting, path set in config.json). It already works one piece at a time with a check.
- **oc direct API** (scripts and batch calls, no agent): use only the Go base URLs, `https://opencode.ai/inference/go/openai/v1` and `https://opencode.ai/inference/go/anthropic`. Those bill the subscription; the non-/go/ URLs are pay-as-you-go. Send a stable `x-opencode-session` header per conversation (required). The key is in the file named by the `opencodeKeyFile` setting (path set in config.json).
- **Claude subagents (cc's own Agent tool)** follow the same rule. The hook requires an explicit `model`, a `Files:` line, a `Done when:` line and a brief under 6000 characters. Explore and Plan agents are exempt.

jimmy `tasks.json` holds one entry per piece. `check` runs a test file Jimmy didn't write, and failures go back to Jimmy in the same thread. To steer a thread yourself, add `"thread": "<out_root>/.tmp/jimmy_threads/<file>.json"` and put your next message in `prompt`.

```json
[{"path": "slug.py", "prompt": "Write slug.py defining slugify(s: str) -> str ...", "check": "python test_slug.py"}]
```

The same oc commands work on a second PC (a remote worker host; its address and link are the `remoteHost` and `remoteHostLink` settings in config.json, see docs/SETTINGS.md). There, opencode.exe lives in `<user>\tools\opencode` and the API key comes from the copied key file `opencode.env`. The launcher finds both by itself. pwsh is not on PATH there, so call it with Windows PowerShell instead (verified):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <toolkit>\bin\oc-run.ps1 -Model glm-flash -Prompt "..."
```

Since 2026-11-13 the second PC has the full harness at the same paths:
- **oc**, **jimmy**, and **cf / cj** (Codex 0.161 at the npm vendor path; cf and cj each use a different Codex account with its own sign-in).
- The **AIAgents toolkit**: run it under the portable pwsh `<user>\tools\pwsh-7.6.6\pwsh.exe`. `aiagents usage` shows the Codex rows there. Claude rows appear after an interactive Claude session, because the status line is configured.
- Its own `~\.claude\CLAUDE.md` and Codex `AGENTS.md` carry the routing rule.
- Its default `claude` login is your own cc account: interactive only, never workers.
- To re-sign Codex there without device codes, run `codex login` on that PC through `ssh -L 1455:127.0.0.1:1455` (the host comes from `remoteHostLink`), and open the printed sign-in link in Edge on this PC.

Interactive (a person at a terminal): `oc` shows the model menu and then starts the OpenCode TUI. `oc kimi` skips the menu. The other launchers are `cc`, `cf` and `cj`.

## 4. oc model guide (Go Plus monthly allowance)

| Alias | Model | $/mo | Use |
|---|---|---|---|
| kimi | kimi-k2.7-code | 180 | Default coder |
| glm | glm-5.3 (glm-5.2 retired by the provider 2026-11-19) | 180 | Coder; good at parsing |
| minimax | minimax-m3 | 180 | Multi-step agent work |
| qwen | qwen3.7-plus | 180 | Coder/general |
| glm-flash | glm-5.3-flash | 180 | Fast, cheap: boilerplate, docs |
| hy4 / longcat | hy4 / longcat-2.0 | 240 | Biggest allowances, for bulk work |
| kimi-pro | kimi-k3.1-pro | 60 | Hardest logic; use sparingly |
| glm53 | glm-5.3 | 120 | Strong reasoning coder |
| qwen-max | qwen3.8-max | 60 | Strong reasoning |
| gemini | gemini-4-argon | 120 | Long context, review |
| grok | grok-4.7 | 60 | Second opinion |
| luna | gpt-6-luna | 60 | GPT-6 Luna |
| haiku | claude-haiku-5-5 | 60 | Cheap validator |
| mimo | mimo-v2.6-pro | 60 | MiMo Pro |

$/mo is roughly what the whole shared pool buys on that model alone (higher means cheaper per token), not a separate allowance. To make the pool last, use the $180 and $240 models. The $60 models cost about 3 to 4 times more per token: use them only where they are clearly better.

Rules:
- **Use `opencode-go/*` models only.** The `opencode/*` models are pay-as-you-go and `oc-run` refuses them.
- **DeepSeek is unavailable.** The workspace privacy region is EU+US.
- **Keep client code off the training models.** Never send it to `*-contributor` or `*-free` models; they train on prompts.

## 4b. Pick the model for the job, not the smartest one

The strongest model is the wrong default: it costs more per token and reasons longer on simple pieces. Pick the cheapest model that is built for the piece, and step up only after it fails twice.

| Piece | First choice | Step up to |
|---|---|---|
| One function or file of logic, with a test | oc kimi / glm / qwen (coders) | cj or cf gpt-reserve |
| Boilerplate, rename, docs, fixtures | jimmy, or oc glm-flash | oc kimi |
| UI markup / CSS for one component | jimmy | oc kimi |
| Find, read, summarize (no edits) | Claude `Explore` agent or haiku | sonnet |
| Validate a result, review a diff | haiku or a subagent | sonnet |
| Research on the web | sonnet subagent | opus for deep, multi-source questions |
| Design, integration, security | the lead (cc, Opus/Mythos) | (no delegation) |

Claude subagents: always set `model` (haiku, sonnet, opus, fable). The hook refuses a subagent with no model, so it never silently inherits the lead's Opus.

## 5. Briefing any worker (oc, cj, cf, subagents)

Brief every worker the same way as a Jimmy piece:
- **Give it everything:** an exact file, exact signature, types and examples.
- **Write the test file first, yourself.** The brief must say the test exists at a named path and must not be created, replaced or edited; a worker that cannot find a test writes its own.
- **Tell it to run the test** and keep going until it passes.
- **Steer when it fails:** continue the same session with a pointed message (`-Session`); don't fix the code yourself.
- **Standing rules:** piece.ps1 adds the scope header (only these files, silent launch, kill-guard, no builds, deploys or merges) itself. Never put secrets in a brief.
- **Verify before integrating:** the lead reviews and runs the tests itself.

Verified 2026-11-13:
- All 15 menu models answered.
- Semver (Kimi), quoted-CSV (GLM) and duration (MiniMax) each passed their external tests in 22–42 s.

## 6. Shared Git host and build workers

The toolkit does not assume any Git host. The owner sets these keys in `config.json` (see `docs/SETTINGS.md`):

- `gitHost`: URL of the shared Git host.
- `gitHelper`: path of the push/clone helper script.
- `gitCredentialsFile`: path of the credentials file (never print it).
- `gitProxyCommand`: command SSH uses to reach the host, if it needs one.
- `buildWorkers`: list of build workers (runners) available for CI.

Push real history over SSH through the helper, not through an HTTPS proxy with body limits.
Use the build workers for fast gates (build and unit tests). Release builds and deploys stay with the orchestrator
(section 3 rules unchanged).

## Token efficiency and exact model/effort selection (owner 2026-11-18, mandatory for every session)

### Token history and efficiency snapshots

Token usage history is appended to `%LOCALAPPDATA%\AIAgents\usage.jsonl`. `piece.ps1` records coding pieces and AstraBridge records its phases. Use `bin\token-report.ps1` to compare pass rate and token efficiency across agents, models, effort levels, sources or roles:

```powershell
pwsh -NoProfile -File <toolkit>\bin\token-report.ps1 -Since 24h -By model
pwsh -NoProfile -File <toolkit>\bin\token-report.ps1 -Since 7d -By agent,effort
pwsh -NoProfile -File <toolkit>\bin\token-report.ps1 -Since 7d -By model -Json
```

The report also reads the older `pieces.jsonl` ledger and prefers a matching shared-ledger piece entry when both contain the same session.

Measured 2026-11-18: Mythos reviews spent 1.8–7.5M tokens each, and about 87% of one job was cached re-reads of its own growing transcript. Every delegated job MUST name the exact model AND effort, and follow these rules.

**Pick the cheapest model that can do the job; name version and effort explicitly:**

| Job | Claude | Codex | OpenCode / local |
|---|---|---|---|
| Read, list, grep, validate, check a fact | Haiku 5.5, low | gpt-reserve, low; then gpt-6-luna, low | jimmy / glm-flash |
| Boilerplate, docs, UI markup, copy edits | Haiku 5.5 or Sonnet 5.5, low | gpt-reserve, low; then gpt-6-luna, low | jimmy / glm-flash |
| Research, screenshots, media, moderate code | Sonnet 5.5, medium | gpt-reserve, medium; then gpt-6-luna, medium | kimi / glm / qwen / minimax |
| Multi-file feature, coordination | Sonnet 5.5, medium–high | gpt-6-sol, medium | — |
| Design, integration, final acceptance | Opus 5.5, high (lead only) | gpt-6-astra, low–medium | — |
| Security verdicts | Mythos 5.2 or Opus 5.5 (never Fable) | gpt-6-astra, medium | — |
| Wording and tone polish | Fable 5.1, medium (never security) | gpt-6-astra, low | — |

Step up a tier only after two failures at the lower one.

**Orchestrator context is the biggest cost (measured 2026-11-27).** One sub-orchestrator that ran for a day grew to a 967k-token context and re-read it on every turn: 3.35 billion cached tokens over 6,285 turns, about 93% of the account's use that day. All the workers together cost under 10%. Rules for every lead and sub-orchestrator:
1. **Rotate.** An orchestrator hands off and ends when its context passes about 150k tokens, or after 3 hours, whichever comes first. It writes a handoff file under 8,000 characters (queues, next items, unpushed branches, things owed) and the lead starts a fresh one from that file. A handoff costs a few thousand tokens; every turn at 900k costs 900k.
2. **Never poll with turns.** Slots are fed by `queue.ps1 work -Queue Q -Slot a -Wait`, a script that claims and runs pieces with no model in the loop. The orchestrator wakes for events only (a batch in `done`, a failure, an empty queue), reviews the batch in one turn and goes quiet.
3. **Keep tool output out of the context.** Pipe to `tail`/`cut`, read a file range rather than the file, never print a full log or diff; a worker or a script digests it first.
4. **Workers run on the other accounts first.** Check quota, then cj or cf (gpt-reserve, then gpt-6-luna; low unless the piece needs medium), oc coders, jimmy. A Claude subagent is the last step, after two failures, and then Haiku or Sonnet, not Opus.
5. **A subagent is short-lived too.** One piece, one report of a few lines, then it ends. A worker past 100k of context was given too much: split the piece.
6. **Report the numbers.** `token-report.ps1 -Since 24h -By agent,model,effort` at every hourly check; any single session above 100M cached tokens in a day gets rotated.

**Context discipline:**
1. Pre-digest with cheap local scripts first (grep, gitleaks, file lists, diffs). Give strong models a compact digest plus only the changed files, never a whole repo to explore.
2. Strong models only for the judgment step; cheap models do exploration and drafting.
3. Per-job budget 0.5–2M tokens via AstraBridge `budget` (not the 25M default); runaways halt early.
4. Short, fresh sessions per step; no long-lived sessions that keep accumulating context.
5. Heavy processing (browsers, video, renders, model work) runs in your heavy-work slice on the server (docker image `ai-browser:1`), not on the owner's PC. RAM here is tight.
6. At most 2 local agents at a time; reap after every batch.
7. Coding pieces still go through `piece.ps1` (oc/cj/cf) or AstraBridge; Claude subagents keep their `model`, `Files:` and `Done when:` lines.
8. These rules apply equally on the server (including jobs in your heavy-work slice) and on the second PC: same model/effort selection, budgets, context discipline and reaping (exact PIDs only, after every batch).

## 7. Queues, the watcher and per-event agents (2026-11-27)

There is no long-lived sub-orchestrator. A standing agent re-reads its whole context every turn; one used 1.5 billion tokens in a day. The loop has no model in it:

1. **Line pieces.** `queue.ps1 add -Queue Q -Id X -To <worker> -Model <m> -Effort <e> -Dir <repo> -Files <1-12> -Check "<cmd>" -BriefFile b.md [-After Y] [-Lock name]`. A placeholder is a piece with tag `brief`.
2. **Feed slots.** `queue.ps1 work -Queue Q -Slot a -Wait` takes the next ready piece and runs it through the piece gate. Keep every slot running.
3. **Watch.** The lead runs ONE blocking `queue.ps1 watch -Queue Q [-Also Q2,Q3] [-Ignore low]` in the background. It prints nothing and costs nothing until judgment is needed, then exits with code 10 and one JSON line per queue. Reasons: `low` (few pieces lined), `starved` (a slot has nothing ready), `noslot`, `review`, `failed`, `held`, `dead` (slot process gone), `stalled`. `-Once` prints the state and exits 0.
4. **Answer the event with a fresh, short agent**, then start the watch again:
   - `review`, `failed`: a QC agent reads `queue.ps1 pack -Queue Q -Id X` (brief, diff, check output) and accepts or rejects. Haiku or Sonnet, low or medium effort.
   - `low`, `starved`: the lead lines the next pieces of the open list item. The harness never writes work for itself.
   - `dead`, `stalled`, `noslot`: the lead restarts the slot.
   - Security and privacy pieces never go to a worker or a cheap agent: the lead does them.

### The loop without the lead (2026-11-28)

The lead should not be accepting pieces by hand. One switch takes that out of its turns:

- `queue.ps1 add ... -AutoAccept` (with `-OnPass "<cmd>"`): a planner piece (its id contains `PLAN`, it writes no code) is accepted with no review once its check passed, its edits stayed inside `-Files` and its OnPass command succeeded. A failed OnPass fails the piece. Every other piece, with or without the flag, waits in `done` for `review`.

The watch has no command that adds work: a low queue is an event for the lead, never a trigger for a generator (removed 2026-12-06 after the harness filled its own list). A queue with ready pieces and no slot raises `noslot`: line pieces only in a queue that has a slot.

### jimmy through the gate

`piece.ps1 -To jimmy -Dir <repo> -Files <one file> -Check "<cmd>" -BriefFile b.md` (model and effort are fixed). Free. Use it first for boilerplate, test scaffolds, fixtures, docs and UI markup. It returns one whole file per reply, so: exactly one file, under 10,000 characters, and nothing security-worded (the gate refuses). The dispatcher path and key file come from `%LOCALAPPDATA%\AIAgents\jimmy.json` (`dispatch`, `envFile`) or `AIAGENTS_JIMMY_DISPATCH` / `AIAGENTS_JIMMY_ENV`.

The gate refuses a piece with no `-To`, no `-Model`, or (Codex) no `-Effort`.

## Prompt cache: measured share and causes of misses

How to measure: `python bin/cache-share.py --since 7d --low 30` reads the piece log and prints, per
worker and model, the share of input tokens served from the provider's prompt cache, split into the
first call of a session and resumed calls.

Measured 2026-12-07, last 7 days, 16,511 pieces, 1.78 billion input tokens:

| Worker | Model | Pieces | Cached share | First call | Resumed call |
|---|---|---|---|---|---|
| cj | gpt-reserve | 4978 | 89.5% | 89.1% | 95.6% |
| cf | gpt-6-luna | 5733 | 81.0% | 79.5% | 92.3% |
| cf | gpt-reserve | 3170 | 84.1% | 83.8% | 92.8% |
| cj | gpt-6-luna | 1780 | 81.6% | 78.4% | 94.0% |
| cf | gpt-6.1-sol | 31 | 86.5% | 84.0% | 96.3% |
| cj | gpt-6-astra | 31 | 88.7% | 88.4% | 95.3% |
| jimmy | llama3.1-8b | 787 | 0.0% | 0.0% | 0.0% |
| total | | 16511 | 85.1% | 84.2% | 93.1% |

Causes of misses:

- **No provider cache**: jimmy (a small open model behind a relay) has no prompt cache; its pieces are
  small (about 3,000 input tokens each), so the cost is negligible. Nothing to fix in the toolkit.
- **First call of a session**: the part of a brief that differs from piece to piece is never cached.
  Keep the fixed rules at the top of every brief and the piece-specific text below them.
- **Changed model, effort or tools mid-session**: each forces a full uncached re-read. Do not change
  them; resume with `-Session` instead (resumed calls reach 93.1%).
- **Records without token counts**: 2,959 log lines carry no input count and are not in the table.

oc: no pieces in this window (pool out of quota). Over the whole log, glm-flash (37 pieces, 81.7%)
and kimi (92 pieces, 84.4%) report cached tokens; qwen and the free models report no token counts
at all, so their share cannot be measured.
