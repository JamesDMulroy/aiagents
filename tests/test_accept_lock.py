"""Acceptance locks release only owned state and retain cleanup failures."""
import importlib.util
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.fixture
def mod():
    spec=importlib.util.spec_from_file_location('accept_lock',ROOT/'bin/accept-piece.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m

def test_failed_owner_marker_write_releases_new_empty_lock(tmp_path,monkeypatch,mod):
    lock=tmp_path/'lock'
    def fail(*args,**kwargs):raise OSError('marker write failed')
    monkeypatch.setattr(mod,'_durable_json',fail)
    with pytest.raises(OSError,match='marker write failed'):
        with mod._PieceLock(lock):pass
    assert not lock.exists()

def test_cleanup_failure_is_reported_alongside_body_error(tmp_path,monkeypatch,mod):
    lock=tmp_path/'lock';original=Path.unlink
    def fail(path,*args,**kwargs):
        if path==lock/'owner.json':raise OSError('owned cleanup failed')
        return original(path,*args,**kwargs)
    with pytest.raises(Exception) as info:
        with mod._PieceLock(lock):
            monkeypatch.setattr(Path,'unlink',fail)
            raise ValueError('body failure')
    diagnostic=str(info.value)+' '.join(getattr(info.value,'__notes__',[]))+str(info.value.__cause__)
    assert 'body failure' in diagnostic and 'owned cleanup failed' in diagnostic
    assert lock.exists()

def test_foreign_lock_is_preserved(tmp_path,mod):
    lock=tmp_path/'lock';lock.mkdir();marker=lock/'owner.json';marker.write_text('foreign')
    with pytest.raises(mod.PieceAcceptanceError):
        with mod._PieceLock(lock):pass
    assert marker.read_text()=='foreign'
