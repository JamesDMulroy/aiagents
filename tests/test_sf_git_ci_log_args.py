"""ci-log arguments of bin/sf-git.py are checked before they reach a command line."""
import importlib.util
from pathlib import Path

import pytest

SRC = Path(__file__).resolve().parents[1] / "bin" / "sf-git.py"


def load():
    spec = importlib.util.spec_from_file_location("sf_git_under_test", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_good_arguments_pass():
    m = load()
    assert m.ci_log_args(["list", "org/repo"]) == ("list", "org/repo", "latest")
    assert m.ci_log_args(["show", "my-org/my.repo_1", "4821", "--full"]) == ("show", "my-org/my.repo_1", "4821")


@pytest.mark.parametrize("args", [
    ["list"],
    ["delete", "org/repo"],
    ["list", "org/repo; id"],
    ["list", "org/repo && whoami"],
    ["list", "$(id)/repo"],
    ["list", "org/../repo"],
    ["list", "org"],
    ["show", "org/repo", "1; id"],
    ["show", "org/repo", "`id`"],
    ["show", "org/repo", "latest|cat"],
])
def test_bad_arguments_stop(args):
    with pytest.raises(SystemExit):
        load().ci_log_args(args)


def test_ci_log_never_uses_a_shell():
    assert "shell=True" not in SRC.read_text("utf-8")
