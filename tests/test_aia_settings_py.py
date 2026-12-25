import json
import os
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "bin"))
import aia_settings  # noqa: E402


@pytest.fixture(autouse=True)
def clean_env(monkeypatch, tmp_path):
    for key in list(os.environ):
        if key.startswith("AIAGENTS_"):
            monkeypatch.delenv(key)
    monkeypatch.delenv("LOCALAPPDATA", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("USERPROFILE", str(tmp_path / "home"))


def write_config(path, data):
    path.write_text(data if isinstance(data, str) else json.dumps(data), encoding="utf-8")
    return path


def test_env_beats_file(tmp_path, monkeypatch):
    cfg = write_config(tmp_path / "c.json", {"fooBar": "from-file"})
    monkeypatch.setenv("AIAGENTS_FOO_BAR", "from-env")
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(cfg)) == "from-env"


def test_file_beats_default(tmp_path):
    cfg = write_config(tmp_path / "c.json", {"fooBar": "from-file"})
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(cfg)) == "from-file"


def test_default_when_file_missing(tmp_path):
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(tmp_path / "none.json")) == "dflt"
    assert aia_settings.get_setting("fooBar", config_path=str(tmp_path / "none.json")) is None


def test_default_when_key_absent(tmp_path):
    cfg = write_config(tmp_path / "c.json", {"other": 1})
    assert aia_settings.get_setting("fooBar", 7, config_path=str(cfg)) == 7


def test_broken_json_gives_default(tmp_path):
    cfg = write_config(tmp_path / "c.json", "{not json")
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(cfg)) == "dflt"


@pytest.mark.parametrize("text", ["[1, 2]", '"text"', "3", "null"])
def test_non_object_file_gives_default(tmp_path, text):
    cfg = write_config(tmp_path / "c.json", text)
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(cfg)) == "dflt"


def test_unreadable_file_gives_default(tmp_path):
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(tmp_path)) == "dflt"


def test_binary_file_gives_default(tmp_path):
    cfg = tmp_path / "c.json"
    cfg.write_bytes(b"\xff\xfe\x00\x80")
    assert aia_settings.get_setting("fooBar", "dflt", config_path=str(cfg)) == "dflt"


def test_json_in_env_gives_list(monkeypatch):
    monkeypatch.setenv("AIAGENTS_ITEM_LIST", '["a", "b", 3]')
    assert aia_settings.get_setting("itemList", []) == ["a", "b", 3]


def test_json_in_env_gives_object(monkeypatch):
    monkeypatch.setenv("AIAGENTS_ITEM_MAP", '{"k": 1}')
    assert aia_settings.get_setting("itemMap") == {"k": 1}


def test_bad_json_in_env_uses_raw_string(monkeypatch):
    monkeypatch.setenv("AIAGENTS_ITEM_LIST", "[oops")
    assert aia_settings.get_setting("itemList", []) == "[oops"


def test_plain_env_value_is_not_parsed(monkeypatch):
    monkeypatch.setenv("AIAGENTS_COUNT", "12")
    assert aia_settings.get_setting("count", 0) == "12"


def test_tilde_expansion(tmp_path):
    cfg = write_config(tmp_path / "c.json", {"dataDir": "~/data"})
    expected = os.path.expanduser("~/data")
    assert expected.startswith(str(tmp_path / "home"))
    assert aia_settings.get_setting("dataDir", config_path=str(cfg)) == expected


def test_var_expansion_from_file(tmp_path, monkeypatch):
    monkeypatch.setenv("AIA_TEST_ROOT", "/some/root")
    cfg = write_config(tmp_path / "c.json", {"dataDir": "%AIA_TEST_ROOT%/data"})
    assert aia_settings.get_setting("dataDir", config_path=str(cfg)) == "/some/root/data"


def test_var_expansion_from_env(monkeypatch):
    monkeypatch.setenv("AIA_TEST_ROOT", "/some/root")
    monkeypatch.setenv("AIAGENTS_DATA_DIR", "%AIA_TEST_ROOT%/x")
    assert aia_settings.get_setting("dataDir") == "/some/root/x"


def test_unknown_var_stays(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_TEST_MISSING", raising=False)
    cfg = write_config(tmp_path / "c.json", {"dataDir": "%AIA_TEST_MISSING%/data"})
    assert aia_settings.get_setting("dataDir", config_path=str(cfg)) == "%AIA_TEST_MISSING%/data"


def test_lists_and_objects_not_expanded(tmp_path, monkeypatch):
    monkeypatch.setenv("AIA_TEST_ROOT", "/some/root")
    cfg = write_config(tmp_path / "c.json", {"paths": ["~/a", "%AIA_TEST_ROOT%"], "obj": {"p": "~/b"}})
    assert aia_settings.get_setting("paths", config_path=str(cfg)) == ["~/a", "%AIA_TEST_ROOT%"]
    assert aia_settings.get_setting("obj", config_path=str(cfg)) == {"p": "~/b"}


def test_non_string_values_unchanged(tmp_path):
    cfg = write_config(tmp_path / "c.json", {"n": 5, "flag": False})
    assert aia_settings.get_setting("n", config_path=str(cfg)) == 5
    assert aia_settings.get_setting("flag", True, config_path=str(cfg)) is False


def test_default_is_returned_as_given(tmp_path):
    marker = object()
    assert aia_settings.get_setting("nothing", marker, config_path=str(tmp_path / "none.json")) is marker
    assert aia_settings.get_setting("nothing", "~/x", config_path=str(tmp_path / "none.json")) == "~/x"


def test_env_name_min_free_mb(monkeypatch):
    monkeypatch.setenv("AIAGENTS_MIN_FREE_MB", "512")
    assert aia_settings.get_setting("minFreeMB", 1) == "512"


def test_env_name_claude_alt_config_dir(monkeypatch):
    monkeypatch.setenv("AIAGENTS_CLAUDE_ALT_CONFIG_DIR", "/alt/dir")
    assert aia_settings.get_setting("claudeAltConfigDir") == "/alt/dir"


def test_env_name_helper():
    assert aia_settings.env_name("minFreeMB") == "AIAGENTS_MIN_FREE_MB"
    assert aia_settings.env_name("claudeAltConfigDir") == "AIAGENTS_CLAUDE_ALT_CONFIG_DIR"
    assert aia_settings.env_name("plain") == "AIAGENTS_PLAIN"
    assert aia_settings.env_name("v2Limit") == "AIAGENTS_V2_LIMIT"


def test_settings_path_precedence(tmp_path, monkeypatch):
    assert aia_settings.settings_path() == os.path.join(
        str(tmp_path / "home"), ".local", "share", "AIAgents", "config.json"
    )
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "local"))
    assert aia_settings.settings_path() == os.path.join(str(tmp_path / "local"), "AIAgents", "config.json")
    monkeypatch.setenv("AIAGENTS_CONFIG", str(tmp_path / "env.json"))
    assert aia_settings.settings_path() == str(tmp_path / "env.json")
    assert aia_settings.settings_path(str(tmp_path / "arg.json")) == str(tmp_path / "arg.json")


def test_default_location_is_read(tmp_path, monkeypatch):
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path / "local"))
    (tmp_path / "local" / "AIAgents").mkdir(parents=True)
    write_config(tmp_path / "local" / "AIAgents" / "config.json", {"fooBar": "located"})
    assert aia_settings.get_setting("fooBar", "dflt") == "located"


def test_config_env_override_is_read(tmp_path, monkeypatch):
    cfg = write_config(tmp_path / "env.json", {"fooBar": "via-env-path"})
    monkeypatch.setenv("AIAGENTS_CONFIG", str(cfg))
    assert aia_settings.get_setting("fooBar", "dflt") == "via-env-path"


def test_file_with_bom(tmp_path):
    cfg = tmp_path / "c.json"
    cfg.write_bytes(b"\xef\xbb\xbf" + json.dumps({"fooBar": "bom"}).encode())
    assert aia_settings.get_setting("fooBar", config_path=str(cfg)) == "bom"


def test_module_is_stdlib_only():
    import ast

    tree = ast.parse((Path(__file__).resolve().parent.parent / "bin" / "aia_settings.py").read_text(encoding="utf-8"))
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            names.update(a.name.split(".")[0] for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            names.add((node.module or "").split(".")[0])
    assert names <= set(sys.stdlib_module_names)
