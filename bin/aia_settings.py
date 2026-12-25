import json
import os
import re

_CAPITAL_AFTER_LOWER = re.compile(r"([a-z0-9])([A-Z])")
_VAR_REF = re.compile(r"%([^%]+)%")


def env_name(name):
    return "AIAGENTS_" + _CAPITAL_AFTER_LOWER.sub(r"\1_\2", name).upper()


def settings_path(config_path=None):
    if config_path:
        return str(config_path)
    override = os.environ.get("AIAGENTS_CONFIG")
    if override:
        return override
    local = os.environ.get("LOCALAPPDATA")
    if local:
        return os.path.join(local, "AIAgents", "config.json")
    return os.path.join(os.path.expanduser("~"), ".local", "share", "AIAgents", "config.json")


def _expand(value):
    if not isinstance(value, str):
        return value
    if value == "~" or value.startswith(("~/", "~\\")):
        value = os.path.expanduser(value)
    return _VAR_REF.sub(lambda m: os.environ.get(m.group(1), m.group(0)), value)


def _read_file(path):
    try:
        with open(path, encoding="utf-8-sig") as handle:
            data = json.load(handle)
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}


def get_setting(name, default=None, config_path=None):
    raw = os.environ.get(env_name(name))
    if raw is not None:
        if raw.startswith(("{", "[")):
            try:
                return json.loads(raw)
            except ValueError:
                pass
        return _expand(raw)
    data = _read_file(settings_path(config_path))
    if name in data:
        return _expand(data[name])
    return default
