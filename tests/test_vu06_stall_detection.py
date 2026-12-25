from pathlib import Path


def test_get_signal_detects_stalls_from_latest_piece_log_or_slot_start():
    root = Path(__file__).resolve().parents[1]
    source = (root / "bin" / "queue.ps1").read_text(encoding="utf-8")
    signal = source.split("function Get-Signal", 1)[1].split("switch ($Command)", 1)[0]

    stall_check = signal.split("foreach ($s in $live | Where-Object state -eq 'running')", 1)[1]
    assert '"$($s.piece).*.log"' in stall_check
    assert "Sort-Object LastWriteTimeUtc | Select-Object -Last 1" in stall_check
    assert "if ($log) { $log.LastWriteTimeUtc } else { ([DateTime]$s.since).ToUniversalTime() }" in stall_check
    assert "($now - $moved).TotalMinutes -ge $StallMinutes" in stall_check
