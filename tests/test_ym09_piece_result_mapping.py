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


def test_owner_loss_or_cleanup_error_cannot_be_waived_by_check(tmp_path):
    cases = [{'function': 'Get-PieceFinalResult', 'arguments': {
        'Stop': stop, 'CheckResult': check, 'OutsideEdits': False,
        'WorkerCode': worker_code, 'CheckCode': check_code}}
        for stop in ('', 'time cap')
        for worker_code, check_code, check in [(125, 0, 'pass'), (0, 125, 'fail')]]
    results = decide(tmp_path, cases)
    assert len(results) == len(cases)
    for result in results:
        assert result['Result'] == 'error'
        assert result['ExitCode'] == 4
