# Orchestrator guide (example; `guide()` returns your copy)

Copy this file to the path named by the `guide` setting in the gateway's `config.json`
(default `/etc/orch/GUIDE.md`) and fill it in for your own machines. The gateway serves it to every client
that calls `guide()`, so write it for an assistant that has never seen your setup.

## Machines (`nodes()` shows which are online)

| node | what it is | shell | you run as |
|---|---|---|---|
| `server` | the host that runs the gateway | bash | the gateway's user |
| `<node-name>` | one line: what it is and what lives on it | pwsh or bash | the node agent's user |

### Adding a machine

No gateway restart. The gateway re-reads its `nodes.json` when it changes.
1. On the gateway host: add `"<new random token>": "<node-name>"` to `nodes.json` (mode 600).
2. On the new machine: install `orch/node_agent.py` with a settings file (mode 600) holding the gateway `url`
   and that token, and start it.
3. `nodes()` shows it online. Add a row to the table above.
To remove a machine, delete its line from `nodes.json`; it is refused at once.

## Tools

- `run(node, command, cwd, shell, timeout_s, wait_s)` starts a command and waits up to `wait_s` seconds. If it
  is still running you get a `job_id`: call `job(job_id, wait_s=40)` until `status` is `done`.
- `nodes()` lists the machines; `guide()` returns this text.
- The other tools describe themselves; list them from your client.

## Where things are

Say where the git repositories, project folders, boards and tools live on each node.

## House rules

List your standing orders here: what may never be restarted or deleted, what needs your yes first, how results
are reported.
