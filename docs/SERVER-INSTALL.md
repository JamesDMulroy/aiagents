# Server install

`bin/sf-install.sh` installs `sf-piece` on a host
from the repo, so the installed copies do not drift. No model runs in it.

For each name it compares the sha256 of `<src>/<name>.sh` with `<dir>/<name>`. A changed script
is copied to `.<name>.new`, set to mode 755, the old file is kept as `<name>.prev`, and the new
file is renamed over the target (a running reader never sees half a file).

It refuses (exit 2, nothing written) when a source is missing or fails `bash -n`, and refuses
(exit 3) when the host is BUSY: a chain folder without a `HOLD` file holds a piece job
(`$SF_SPOOL/chains/*/pieces/*.job`). `--force` overrides BUSY.

## Settings (environment)

| Setting | Default | Meaning |
|---|---|---|
| `SF_INSTALL_SRC` | the `bin` folder of the script | folder with `<name>.sh` sources |
| `SF_INSTALL_DIR` | `/usr/local/bin` | target folder, files are `<name>` without extension |
| `SF_INSTALL_NAMES` | `sf-piece` | space-separated names |
| `SF_SPOOL` | `/var/lib/aiagents/spool` | spool root for the BUSY check |
| `SF_INSTALL_PREFIX` | unset: `sudo` | command before every write; empty string: none |

The state folder is `SF_STATE_DIR` (default `/var/lib/aiagents`). To set it once for the machine, put `SF_STATE_DIR=<folder>` in `/etc/aiagents/env` (or the file named by `AIAGENTS_ENV_FILE`); the scripts read it when the variable is not already set.

## Commands

```
bin/sf-install.sh              # install; prints "installed" or "unchanged" per name
bin/sf-install.sh --dry-run    # show what would change; writes nothing; last line "busy" if busy
bin/sf-install.sh --rollback   # put each <name>.prev back over its target
```

## Rule

Install only from a commit that passed the four stages.
