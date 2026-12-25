#!/usr/bin/env python3
"""Move the login tabs of a password workbook into the vault, without a secret touching a screen or a temp file.

  on the PC:      python vault_import_xlsx.py extract <book.xlsx> [--sheets A,B]   -> JSON on stdout
  on the server:  python vault_import_xlsx.py load [--dry]                          <- JSON on stdin
  together:       python vault_import_xlsx.py extract book.xlsx | ssh host '.../python vault_import_xlsx.py load'

Only counts are printed. The workbook is opened read-only and never changed. Running it again updates the same
logins (matched by sheet and row), it does not duplicate them.
"""
import json, re, sys, time, zipfile
import xml.etree.ElementTree as ET

M = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
CORE = {"website": "title", "site": "title", "category": "category", "address": "url", "user-name": "username",
        "username": "username", "user id": "username", "password": "password", "open/closed": "state"}


def _col(ref):
    n = 0
    for ch in re.match(r"[A-Z]+", ref).group(0):
        n = n * 26 + ord(ch) - 64
    return n - 1


def sheets(path):
    """[(title, [(row_number, [cell, ...]), ...])] from an .xlsx, standard library only."""
    z = zipfile.ZipFile(path)
    ss = []
    if "xl/sharedStrings.xml" in z.namelist():
        for si in ET.fromstring(z.read("xl/sharedStrings.xml")).findall(M + "si"):
            ss.append("".join(t.text or "" for t in si.iter(M + "t")))
    rels = {r.get("Id"): r.get("Target") for r in ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))}
    out = []
    for sh in ET.fromstring(z.read("xl/workbook.xml")).find(M + "sheets"):
        t = rels[sh.get(R + "id")].lstrip("/")
        rows = []
        for row in ET.fromstring(z.read(t if t.startswith("xl/") else "xl/" + t)).iter(M + "row"):
            cells = []
            for c in row.findall(M + "c"):
                i, ty, v = _col(c.get("r")), c.get("t"), c.find(M + "v")
                if ty == "s" and v is not None:
                    val = ss[int(v.text)]
                elif ty == "inlineStr":
                    val = "".join(x.text or "" for x in c.iter(M + "t"))
                else:
                    val = v.text if v is not None else ""
                cells.extend([""] * (i + 1 - len(cells)))
                cells[i] = (val or "").strip()
            if any(cells):
                rows.append((int(row.get("r")), cells))
        out.append((sh.get("name"), rows))
    return out


def host_of(url: str) -> str:
    """The host part of an address cell, without www.; empty when the cell is not a web address."""
    m = re.match(r"^(?:https?://)?([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::\d+)?(?:[/?#].*)?$", url.strip().lower())
    if not m or re.fullmatch(r"[\d.]+", m.group(1)):
        return ""
    return re.sub(r"^www\.", "", m.group(1))


def rows_to_entries(sheet: str, rows) -> list:
    """Map one tab to vault entries. The header row is the first one naming both a title and a password column."""
    head = None
    out = []
    for num, cells in rows:
        low = [c.lower() for c in cells]
        if head is None:
            if "password" in low and ("website" in low or "site" in low):
                head = {i: c for i, c in enumerate(cells) if c}
            continue
        e, extra = {}, []
        for i, val in enumerate(cells):
            if not val:
                continue
            name = head.get(i, "")
            key = CORE.get(name.lower())
            if key and key not in e:
                e[key] = val
            else:
                extra.append(f"{name or 'column ' + str(i + 1)}: {val}")
        if not e.get("title") or not (e.get("username") or e.get("password") or e.get("url")):
            continue                                        # a blank line or a section heading
        tags = ["websites-xlsx", sheet.lower()]
        for k in ("category", "state"):
            v = e.pop(k, "")
            if re.fullmatch(r"[A-Za-z &/-]{1,20}", v):
                tags.append(v.lower())
            elif v:
                extra.append(f"{k}: {v}")
        h = host_of(e.get("url", ""))
        out.append({"src": f"{sheet}!{num}", "title": e["title"], "username": e.get("username", ""),
                    "password": e.get("password", ""), "url": e.get("url", ""), "hosts": [h] if h else [],
                    "notes": "\n".join(extra), "tags": tags})
    return out


def extract(path: str, only=None) -> list:
    out = []
    for title, rows in sheets(path):
        if only is None or title in only:
            out += rows_to_entries(title, rows)
    return out


def load(entries: list, v, dry: bool = False) -> dict:
    """Add or update entries in vault v, matched by their src. One save."""
    import secrets
    data = v.load()
    by_src = {e.get("src"): i for i, e in data["entries"].items() if e.get("src")}
    added = updated = 0
    for n in entries:
        eid = by_src.get(n["src"])
        if eid:
            updated += 1
        else:
            eid, added = secrets.token_hex(6), added + 1
            data["entries"][eid] = {"created": time.time()}
        data["entries"][eid].update({k: val for k, val in n.items() if val not in ("", [], None)}, updated=time.time())
    if not dry:
        v.save(data)
    return {"added": added, "updated": updated, "total": len(data["entries"]), "dry": dry}


def main(argv):
    if argv[:1] == ["extract"]:
        only = set(argv[argv.index("--sheets") + 1].split(",")) if "--sheets" in argv else None
        rows = extract(argv[1], only)
        if "--count" in argv:
            by = {}
            for r in rows:
                s = by.setdefault(r["src"].split("!")[0], {"logins": 0, "with_password": 0, "with_host": 0})
                s["logins"] += 1; s["with_password"] += bool(r["password"]); s["with_host"] += bool(r["hosts"])
            print(json.dumps(by, indent=1))
        else:
            sys.stdout.write(json.dumps(rows))
        return 0
    if argv[:1] == ["load"]:
        import os
        sys.path.insert(0, os.environ.get("ORCH_DIR", os.path.dirname(os.path.abspath(__file__))))
        import vault
        cfg = json.load(open(os.environ.get("ORCH_CONFIG", "/etc/orch/config.json")))
        state = cfg.get("state_dir", "/var/lib/orch")
        v = vault.Vault(cfg.get("vault_file", state + "/vault/vault.bin"), cfg.get("vault_key_file", "/etc/orch/vault.key"))
        print(json.dumps(load(json.load(sys.stdin), v, "--dry" in argv)))
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
