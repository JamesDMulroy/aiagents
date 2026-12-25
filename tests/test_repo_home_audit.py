from pathlib import Path
import json

import pytest

from tools.repo_home_audit import audit, main, to_projects


def test_audit_classifies_immediate_children_and_ignores_nested_repos(tmp_path: Path) -> None:
    with_folder_git = tmp_path / "folder_git"
    (with_folder_git / ".git").mkdir(parents=True)

    worktree_git = tmp_path / "worktree_git"
    worktree_git.mkdir()
    (worktree_git / ".git").write_text("gitdir: ../.git/worktrees/example\n")

    plain = tmp_path / "plain"
    plain.mkdir()

    nested = tmp_path / "nested"
    (nested / "grandchild" / ".git").mkdir(parents=True)

    skipped = tmp_path / "skip_me"
    (skipped / ".git").mkdir(parents=True)

    hidden = tmp_path / ".hidden"
    (hidden / ".git").mkdir(parents=True)

    (tmp_path / "loose_file.txt").write_text("ignored")

    result = audit(tmp_path, skip={"skip_me"})

    assert result == {
        "with_repo": ["folder_git", "worktree_git"],
        "without_repo": ["nested", "plain"],
        "nested": ["nested"],
    }


def test_main_without_folder_or_setting_returns_usage_error(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.delenv("AIAGENTS_WORKSPACE_ROOT", raising=False)
    monkeypatch.setenv("AIAGENTS_CONFIG", str(tmp_path / "missing.json"))

    assert main([]) == 2
    assert "usage: repo_home_audit.py <workspace folder> (or set workspaceRoot)" in capsys.readouterr().err


def test_main_uses_workspace_root_setting(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    (tmp_path / "plain").mkdir()
    monkeypatch.setenv("AIAGENTS_WORKSPACE_ROOT", str(tmp_path))
    monkeypatch.setenv("AIAGENTS_CONFIG", str(tmp_path / "missing.json"))

    assert main([]) == 0


def test_source_has_no_company_name() -> None:
    source = (Path(__file__).resolve().parent.parent / "tools" / "repo_home_audit.py").read_text(encoding="utf-8")

    assert ("Summit" + "Flux").lower() not in source.lower()


def test_to_projects_returns_push_planner_shape_and_excludes_nested() -> None:
    result = {"with_repo": ["A"], "without_repo": ["B", "C"], "nested": ["C"]}

    assert to_projects(result, "C:/Proj/Acme") == [
        {
            "name": "B",
            "path": "C:/Proj/Acme/B",
            "has_git": False,
            "forge_repo_exists": False,
            "branch": "main",
        }
    ]


def test_to_projects_normalizes_backslashes() -> None:
    result = {"with_repo": [], "without_repo": ["B"], "nested": []}

    assert to_projects(result, r"C:\Proj\Acme") == [
        {
            "name": "B",
            "path": "C:/Proj/Acme/B",
            "has_git": False,
            "forge_repo_exists": False,
            "branch": "main",
        }
    ]


def test_to_projects_returns_empty_for_no_missing_repositories() -> None:
    assert to_projects({"with_repo": ["A"], "without_repo": [], "nested": []}, "C:/Work") == []


def test_main_projects_out_writes_missing_projects_only(tmp_path: Path) -> None:
    (tmp_path / "a").mkdir()
    (tmp_path / "b" / ".git").mkdir(parents=True)
    output_path = tmp_path / "p.json"

    assert main([str(tmp_path), "--projects-out", str(output_path)]) == 0
    assert json.loads(output_path.read_text(encoding="utf-8")) == [
        {
            "name": "a",
            "path": (tmp_path / "a").as_posix(),
            "has_git": False,
            "forge_repo_exists": False,
            "branch": "main",
        }
    ]

    no_output_path = tmp_path / "no-output.json"
    assert main([str(tmp_path)]) == 0
    assert not no_output_path.exists()



@pytest.mark.parametrize("output_args", [
    ["--projects-out"], ["--projects-out", ""], ["--projects-out", "  "],
    ["--projects-out", "one", "--projects-out", "two"],
])
def test_invalid_output_arguments_return_before_finding_workspace(output_args) -> None:
    assert main(["nonexistent-synthetic-workspace", *output_args]) == 2


def test_directory_output_rejected_before_audit(tmp_path: Path) -> None:
    assert main(["nonexistent-synthetic-workspace", "--projects-out", str(tmp_path)]) == 2
