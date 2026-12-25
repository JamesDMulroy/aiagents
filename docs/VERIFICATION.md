# Verification and acceptance

Run automation through a verified hidden outer launcher and hidden children. Use a repository-local scratch directory for TEMP/TMP. Never launch a visible terminal merely to run tests.

## Automated checks

- Parse PowerShell source before running tests.
- Run Pester over `tests/*.Tests.ps1` in an isolated worker.
- `tests/lifetime.integration.py` starts an isolated shell, verifies its child is alive, ends the shell, and waits on the exact child handle to verify kernel cleanup.
- Verify the hidden worker has no console and no inherited interactive UI environment, preserves stdout/stderr/exit code, and exits after its descendants.
- Exercise installer idempotence with temporary settings. Preserve the owner's default and unrelated profiles. Check that the admin `tabColor` is red, its background matches the normal AI profile, and its `elevate` setting is false. The normal profile points to `aipwsh-init.ps1`; the Admin profile points to `aipwsh-admin.ps1`, which is designed to start the initializer using inline sudo. These are source and fixture expectations, not live Windows acceptance.
- Check that both Codex homes have the same model default and that any disabled hooks remain disabled during terminal acceptance. If hooks are re-enabled later, run `tests/hooks-engine.integration.py` through the hidden launcher for each home and observe the actual app-server lifecycle, including completed hook events and silent launches.

## Interactive acceptance still required

1. Open one new AI PowerShell tab. It should contain the native PowerShell pane and one compact footer pane whose list begins at its first row. Wheel and Page Down should move through the full footer list while the command pane stays at its latest prompt. Switch away and back; both panes should repaint.
2. Run Claude, Codex, and another installed CLI in turn. Arguments and input must reach the CLI; the same footer remains. Count processes/panes before and after each launch.
3. Run representative background commands. Observe the entire launch chain, including external runtime helpers. A child reporting `GetConsoleWindow() == 0` is necessary evidence, not a complete desktop observation.
4. Open an Admin AI PowerShell profile. Confirm the elevated identity, red **tab** with the normal AI background, and the same shell, editing, AI commands, and footer behavior. The intended Admin shell runs inside the existing non-elevated window through inline sudo. Verify this and the behavior if sudo is missing or denied on native Windows; do not infer observed behavior from fixture settings.
5. Close the test tab and verify its owned processes end. Preserve all other user sessions and required scheduled jobs.

Record the exact versions, test counts, process identities and remaining gaps. Never claim popup-free operation from unit tests alone.
