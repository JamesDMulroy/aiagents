from piece_result_probe import decide


def test_worker_failure_and_cap_precedence(tmp_path):
    specs = [('', 'pass', 'pass', 0), ('', 'fail', 'fail', 1), ('', 'done', 'error', 4),
             ('time cap', 'pass', 'stopped', 3), ('step cap', 'fail', 'stopped', 3)]
    cases = [{'function': 'Get-PieceFinalResult', 'arguments': {
        'Stop': stop, 'CheckResult': check, 'OutsideEdits': False, 'WorkerCode': 7}}
        for stop, check, _, _ in specs]
    for (_, _, expected, code), result in zip(specs, decide(tmp_path, cases)):
        assert result['Result'] == expected
        assert result['ExitCode'] == code
