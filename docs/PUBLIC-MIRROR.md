# Public mirror

## What it does

Runs the secret gate tools/export-public.ps1, then pushes the exported copy to a personal GitHub repo.

The gate stops on any file that matches a private pattern. A hit of a built-in rule that was read and found harmless (a test fixture, the toolkit's own server folder) is listed in tools/public-export.reviewed.json with its file, rule name and exact count. A different count stops the export again. Names set in the config's privatePatterns can never be listed.

## Dry run first

```powershell
pwsh -NoProfile -File tools\mirror-to-github.ps1 -Repo <repo> -Remote git@github.com:<user>/<name>.git -KeyFile <path to the key file>
```

## Apply

Add `-Apply` to perform the push.

## Rules

- The key is passed by path only and is never printed.
- A gate hit stops the push.
- Check every repo first with `tools\check-public-ready.ps1`.
