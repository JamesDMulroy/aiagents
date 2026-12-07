from piece_result_probe import decide


def test_passed_check_does_not_waive_reached_cap(tmp_path):
    result, = decide(tmp_path, [{'function': 'Get-PieceFinalResult', 'arguments': {
        'Stop': 'token cap', 'CheckResult': 'pass', 'OutsideEdits': False, 'WorkerCode': 0}}])
    assert result['Result'] == 'stopped'
    assert result['ExitCode'] == 3
