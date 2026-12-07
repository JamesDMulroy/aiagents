from piece_result_probe import decide


def test_every_check_and_scope_combination_preserves_cap_stop(tmp_path):
    cases = [{'function': 'Resolve-PieceCapResult', 'arguments': {
        'CapReached': True, 'CheckPassed': passed, 'OutsideEdits': outside,
        'CapText': 'step cap'}} for passed in (False, True) for outside in (False, True)]
    for result in decide(tmp_path, cases):
        assert result['Result'] == 'stopped'
        assert result['ExitCode'] == 3
