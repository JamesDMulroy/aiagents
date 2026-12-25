from piece_result_probe import decide


def test_no_cap_type_gets_success_waiver(tmp_path):
    cases = [{'function': 'Resolve-PieceCapResult', 'arguments': {
        'CapReached': True, 'CheckPassed': True, 'OutsideEdits': False,
        'CapText': reason}} for reason in ('token cap', 'step cap', 'time cap')]
    for result in decide(tmp_path, cases):
        assert result['OverCap'] is False
        assert result['Result'] == 'stopped'
        assert result['ExitCode'] == 3
