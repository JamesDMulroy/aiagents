# Placement: known limits

These limits of the placement settings are known and not solved yet.

- **Broken settings file**: when the settings file is not valid JSON, every status and claim stops with an error until the file is fixed. The last good settings are not kept.
- **Different files on different machines**: each machine reads its own settings file. Nothing checks that the files agree.
- **Helper in use**: a helper is on one machine, but two slots of that machine can use it at the same time. There is no lock for a helper.
- **Helper machine is off**: a piece that needs a helper waits for ever when the helper's machine is off. Nobody is told.
- **Long waits**: a piece that cannot be placed stays pending. The reason is only shown by the status command; there is no alert.
- **Wrong names**: a misspelt machine, worker or helper name is not reported. A misspelt helper gives the reason "is not in the settings".
- **No list means all**: a machine with no list of workers accepts every worker. There is no explicit word for "all".
- **Settings are read every 30 seconds**: a change to the file can take up to 30 seconds to apply.

See PLACEMENT.md for the settings.
