import json
import re
from pathlib import Path

EXAMPLE = Path(__file__).resolve().parents[1] / "config" / "config.example.json"

EXPECTED = {
    "usageRefreshSec": 120,
    "keepaliveSec": 600,
    "minFreeMB": 0,
    "panelSize": 0.2,
    "claudeAltKeyFile": "",
    "claudeAltConfigDir": "",
    "claudeAltAddDirs": [],
    "claudeExe": "",
    "claudeAccountLabels": {},
    "pieceProviders": {},
    "opencodeKeyFile": "",
    "opencodeExtraDirs": [],
    "opencodeUserAgent": "aiagents-oc-usage",
    "workspaceRoot": "",
    "codexExe": "",
    "ji" + "mmyDispatcher": "",
    "ji" + "mmyKeyFile": "",
    "gitHost": "",
    "gitHelper": "",
    "gitCredentialsFile": "",
    "gitProxyCommand": "",
    "buildWorkers": [],
    "remoteHost": "",
    "remoteHostLink": "",
    "claudeCreditKeyFile": "",
    "tunnelServer": "",
    "gitHostUrl": "",
    "gitSshUrlTemplate": "",
    "runnerCloneBase": "",
    "runnerDefaultRepo": "",
    "runnerSpoolDir": "",
    "runnerSpoolOwner": "",
    "runnerWorkDir": "",
    "gitSshProxyHost": "",
}

EMAIL = re.compile(r"[^\s@]+@[^\s@]+\.[^\s@]+")


def _load():
    return json.loads(EXAMPLE.read_text(encoding="utf-8"))


def _strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for key, item in value.items():
            yield key
            yield from _strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from _strings(item)


def test_file_is_valid_json_object():
    assert isinstance(_load(), dict)


def test_has_help_string():
    data = _load()
    assert isinstance(data.get("_help"), str) and data["_help"].strip()


def test_has_every_setting_key_with_neutral_value():
    data = _load()
    for key, value in EXPECTED.items():
        assert key in data, key
        assert data[key] == value, key
        assert type(data[key]) is type(value), key


def test_no_unexpected_keys():
    assert set(_load()) == set(EXPECTED) | {"_help"}


def test_help_does_not_claim_empty_means_unset():
    text = _load()["_help"].lower()
    assert "mean not set" not in text
    assert "means not set" not in text


def test_no_backslash_path_or_email_in_any_string():
    for text in _strings(_load()):
        assert "\\" not in text, text
        assert not EMAIL.search(text), text
    raw = EXAMPLE.read_text(encoding="utf-8")
    assert not EMAIL.search(raw)
