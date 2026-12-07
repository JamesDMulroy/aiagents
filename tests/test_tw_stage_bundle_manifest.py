from pathlib import Path
import re


STAGE_BUNDLE = Path(__file__).parents[1] / "tools" / "stage-bundle.ps1"


def _assignment(script: str, name: str) -> str:
    match = re.search(
        rf"\${name}\s*=\s*@\((.*?)\)",
        script,
        flags=re.DOTALL,
    )
    assert match, f"Could not find ${name} assignment"
    return match.group(1)


def test_stage_bundle_manifest_and_skip_rules():
    script = STAGE_BUNDLE.read_text(encoding="utf-8")

    include = _assignment(script, "include")
    for item in (
        "AIAgents.psd1",
        "AIAgents.psm1",
        "package.json",
        "package-lock.json",
        "src",
        "bin",
        "statusline",
    ):
        assert re.search(rf"['\"]{re.escape(item)}['\"]", include)

    skip_name = re.search(r"\$SkipName\s*=\s*(['\"])(.*?)\1", script, re.DOTALL)
    assert skip_name, "Could not find $SkipName assignment"
    for item in ("\\.git", "node_modules", "\\.tmp"):
        assert item in skip_name.group(2)


ROOT = STAGE_BUNDLE.parents[1]
HARNESS_ONLY = ("piece.ps1", "queue.ps1", "remote-gate.ps1", "sf-piece.sh", "reset-check.ps1", "oc-run.ps1")


def _bin_ship() -> set[str]:
    script = STAGE_BUNDLE.read_text(encoding="utf-8")
    return set(re.findall(r"['\"]([^'\"]+)['\"]", _assignment(script, "BinShip")))


def _started_by(text: str, names: list[str]) -> set[str]:
    # A bare mention in a comment does not start anything.
    code = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith(("#", "//")))
    return {name for name in names if name in code}


def test_stage_bundle_ships_only_listed_bin_scripts():
    script = STAGE_BUNDLE.read_text(encoding="utf-8")
    ship = _bin_ship()
    assert "$BinShip -notcontains $f.Name" in script
    assert ship, "$BinShip is empty"
    for name in ship:
        assert (ROOT / "bin" / name).is_file(), f"$BinShip names a missing file: {name}"
    for name in HARNESS_ONLY:
        assert name not in ship, f"harness script in the bundle: {name}"


def test_stage_bundle_bin_list_covers_what_shipped_code_starts():
    ship = _bin_ship()
    names = sorted(p.name for p in (ROOT / "bin").iterdir() if p.is_file())
    sources = [ROOT / "AIAgents.psm1", *(ROOT / "bin" / n for n in sorted(ship))]
    for folder in ("src", "statusline"):
        sources += [p for p in sorted((ROOT / folder).rglob("*")) if p.is_file() and "__pycache__" not in p.parts]
    missing = {}
    for path in sources:
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        gap = _started_by(text, names) - ship - {path.name}
        if gap:
            missing[str(path.relative_to(ROOT))] = sorted(gap)
    assert not missing, f"shipped code starts bin scripts that are not in $BinShip: {missing}"
