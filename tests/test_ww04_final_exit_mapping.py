from piece_result_probe import decide


def test_uncapped_result_exit_codes(tmp_path):
    expected = {'pass': 0, 'done': 0, 'fail': 1, 'no-change': 1, 'check-timeout': 1, 'stopped': 3, 'error': 4}
    cases = [{'function': 'Get-PieceFinalResult', 'arguments': {
        'Stop': '', 'CheckResult': name, 'OutsideEdits': False, 'WorkerCode': 0}} for name in expected]
    for name, result in zip(expected, decide(tmp_path, cases)):
        assert result['Result'] == name
        assert result['ExitCode'] == expected[name]
