#!/bin/bash
# Install or update forge-preview on the server (run as root from a copy of this folder).
#   bash install.sh            gateway + forge templates + Caddy routes (idempotent)
# Settings come from the environment or from /etc/forge-preview/install.env:
#   FP_GIT_HOST      public host name of the forge (required)
#   FP_FORGE_DATA    the forge's data folder, the one holding repos/ and custom/ (required)
#   FP_PREFIX        install folder (default /opt/forge-preview)
#   FP_FORGE_USER    owner of the forge's files (default forgejo)
#   FP_SLICE         systemd slice for the service (optional)
#   FP_HIDE_PATHS    extra paths the service must not see, space separated (optional)
#   FP_CADDY_FILE    Caddy file that receives the routes (optional: skipped when empty)
#   FP_CADDY_ANCHOR  the upstream line in that file the routes go in front of
#                    (default: a tab, then "reverse_proxy 127.0.0.1:3100 {")
#   FP_CADDY_RELOAD  command that reloads that Caddy (optional)
# Forgejo reads custom templates at start: restart it after the templates change.
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
if [ -f /etc/forge-preview/install.env ]; then set -a; . /etc/forge-preview/install.env; set +a; fi
: "${FP_GIT_HOST:?set FP_GIT_HOST (see the top of this file)}"
: "${FP_FORGE_DATA:?set FP_FORGE_DATA (see the top of this file)}"
PREFIX=${FP_PREFIX:-/opt/forge-preview}
FORGE_USER=${FP_FORGE_USER:-forgejo}
SLICE_LINE=""
if [ -n "${FP_SLICE:-}" ]; then SLICE_LINE="Slice=$FP_SLICE"; fi
HIDE=""
for p in ${FP_HIDE_PATHS:-}; do HIDE="$HIDE -$p"; done

install -d -m755 "$PREFIX"
install -m644 "$SRC/forge_preview.py" "$PREFIX/"
sed -e "s|@GIT_HOST@|$FP_GIT_HOST|g" -e "s|@PREFIX@|$PREFIX|g" -e "s|@FORGE_DATA@|${FP_FORGE_DATA%/}|g" \
    -e "s|@SLICE_LINE@|$SLICE_LINE|" -e "s|@HIDE_PATHS@|$HIDE|" \
    "$SRC/forge-preview.service" > /etc/systemd/system/forge-preview.service
chmod 644 /etc/systemd/system/forge-preview.service
install -d -o "$FORGE_USER" -g "$FORGE_USER" -m755 "${FP_FORGE_DATA%/}/custom/templates/custom"
install -o "$FORGE_USER" -g "$FORGE_USER" -m644 "$SRC"/forgejo/templates/custom/*.tmpl "${FP_FORGE_DATA%/}/custom/templates/custom/"
systemctl daemon-reload
systemctl enable -q forge-preview
systemctl restart forge-preview

# Caddy: the routes between the begin/end markers are rewritten on every run.
F=${FP_CADDY_FILE:-}
if [ -n "$F" ]; then
cp -a "$F" "$F.bak-forge-preview-$(date -u +%Y%m%dT%H%M%SZ)"
ANCHOR=${FP_CADDY_ANCHOR:-$'\treverse_proxy 127.0.0.1:3100 {'}
python3 - "$F" "$SRC/caddy-route.txt" "$ANCHOR" <<'PY'
import sys
path, route_file, anchor = sys.argv[1], sys.argv[2], sys.argv[3]
out, skip = [], False
for line in open(path).read().split("\n"):
    s = line.strip()
    if skip:  # inside the block being replaced
        if s == "# forge-preview end":
            skip = False
        continue
    if s.startswith("# forge-preview begin"):
        skip = True
        continue
    out.append(line)
text = "\n".join(out)
while "\n\n\n" in text:
    text = text.replace("\n\n\n", "\n\n")
assert text.count(anchor) == 1, "the forge upstream line was not found exactly once"
text = text.replace(anchor, open(route_file).read() + anchor)
open(path, "w").write(text.rstrip("\n") + "\n")
PY
if [ -n "${FP_CADDY_RELOAD:-}" ]; then $FP_CADDY_RELOAD; fi
fi
echo "forge-preview installed: $(systemctl is-active forge-preview)"
