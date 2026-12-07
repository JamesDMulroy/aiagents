"""Run the actual gate against a local deterministic Codex CLI substitute."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
SID='00000000-0000-7000-8000-000000000001'

@pytest.mark.parametrize('resume,budget',[(False,500000),(True,500000),('missing',500000),('ambiguous',500000),(False,300000),('interrupted',500000),('fallback-over-budget',300000),('fallback-unavailable',500000),('malformed-stream',500000),('fallback-no-new-usage',500000)])
def test_gate_records_invocation_usage_without_changing_budget(tmp_path,resume,budget):
    kit=tmp_path/'kit';bin=kit/'bin';bin.mkdir(parents=True);(kit/'src').mkdir()
    for name in ['piece.ps1','codex-usage.ps1','check-command.ps1','opencode-launch.ps1','piece-prompt.ps1']:shutil.copy2(ROOT/'bin'/name,bin/name)
    shutil.copy2(ROOT/'src'/'settings.ps1',kit/'src'/'settings.ps1')
    (kit/'AIAgents.psd1').write_text("@{RootModule='AIAgents.psm1';ModuleVersion='1.0.0';GUID='00000000-0000-0000-0000-000000000002'}")
    (kit/'AIAgents.psm1').write_text("function aiagents { param([Parameter(ValueFromRemainingArguments)]$Args) '[]' }; Export-ModuleMember -Function aiagents")
    home=tmp_path/'home';(home/'sessions'/'2026').mkdir(parents=True)
    baseline={'input_tokens':498344,'cached_input_tokens':461440,'output_tokens':4503,'reasoning_output_tokens':792,'total_tokens':502847}
    transcript=home/'sessions'/'2026'/('rollout-fixture-'+SID+'.jsonl')
    transcript.write_text(json.dumps({'type':'event_msg','payload':{'type':'token_count','info':{'total_token_usage':baseline}}})+'\n')
    if resume=='missing':transcript.unlink()
    if resume=='ambiguous':shutil.copyfile(transcript,transcript.with_name('duplicate-'+SID+'.jsonl'))
    (kit/'src'/'accounts.ps1').write_text("function Get-AiAccount { param([switch]$NoDiscovery) [pscustomobject]@{Alias='cj';Kind='codex';ConfigDir=$env:FIXTURE_CODEX_HOME} }")
    current={'input_tokens':896028,'cached_input_tokens':847360,'output_tokens':7349,'reasoning_output_tokens':1719,'total_tokens':903377} if resume else {'input_tokens':397684,'cached_input_tokens':385920,'output_tokens':2846,'reasoning_output_tokens':927,'total_tokens':400530}
    events=[{'type':'thread.started','thread_id':SID},{'type':'item.completed','item':{'type':'file_change'}},{'type':'turn.completed','usage':current}]
    if resume=='malformed-stream':del current['input_tokens']
    (bin/'codex-launch.ps1').write_text("function codex-cj { Set-Content -LiteralPath result.py -Value 'VALUE = 1'; @'\n"+'\n'.join(json.dumps(x) for x in events)+"\n'@ }")
    if resume in ('interrupted','fallback-over-budget','fallback-unavailable','fallback-no-new-usage'):
        transcript_event=json.dumps({'type':'event_msg','payload':{'type':'token_count','info':{'total_token_usage':current}}})
        events=events[:2]+([{'type':'item.completed','item':{'type':'file_change'}}] if resume=='interrupted' else [])
        transcript_update="Remove-Item -LiteralPath $env:FIXTURE_TRANSCRIPT" if resume=='fallback-unavailable' else "Add-Content -LiteralPath $env:FIXTURE_TRANSCRIPT -Value '"+transcript_event+"'"
        if resume=='fallback-no-new-usage':transcript_update="Add-Content -LiteralPath $env:FIXTURE_TRANSCRIPT -Value '{\"type\":\"response_item\",\"payload\":{}}'"
        (bin/'codex-launch.ps1').write_text("function codex-cj { Set-Content -LiteralPath result.py -Value 'VALUE = 1'; "+transcript_update+"; @'\n"+'\n'.join(json.dumps(x) for x in events)+"\n'@ }",encoding='utf-8')
    work=tmp_path/'work';work.mkdir();brief=tmp_path/'brief.md';brief.write_text('Write result.py fixture.')
    local=tmp_path/'local';local.mkdir()
    scratch=tmp_path/'scratch';scratch.mkdir()
    args=[shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(bin/'piece.ps1'),'-To','cj','-Model','fixture','-Effort','medium','-Dir',str(work),'-Files','result.py','-BriefFile',str(brief),'-Check',"if (-not (Test-Path result.py)) { throw 'missing result' }",'-NoAutoRetry']
    args+=['-Budget',str(budget)]
    if resume=='interrupted':args+=['-MaxSteps','1']
    if resume:args+=['-Session',SID]
    p=subprocess.run(args,env={**os.environ,'LOCALAPPDATA':str(local),'FIXTURE_CODEX_HOME':str(home),'FIXTURE_TRANSCRIPT':str(transcript),'AIAGENTS_WORKER_EXECUTION_FILE':'','TEMP':str(scratch),'TMP':str(scratch)},capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    leaked_prompts=list(scratch.glob('piece-*.md'))
    for leaked in leaked_prompts:leaked.unlink()
    assert not leaked_prompts,'Gate must remove its prompt on baseline refusal or usage errors too'
    if resume in ('missing','ambiguous'):
        assert p.returncode!=0
        assert not (work/'result.py').exists(),'Invalid baseline must refuse before model launch'
        assert 'baseline' in (p.stdout+p.stderr).lower()
        return
    expected_exit=4 if resume in ('fallback-unavailable','malformed-stream','fallback-no-new-usage') else (3 if budget<400530 or resume=='interrupted' else 0)
    assert p.returncode==expected_exit,p.stdout+p.stderr
    records=[json.loads(x) for x in (local/'AIAgents'/'pieces.jsonl').read_text(encoding='utf-8-sig').splitlines()]
    record=records[-1]
    if resume in ('fallback-unavailable','malformed-stream','fallback-no-new-usage'):
        assert record['tokens'] is None and record['usage']['status'] in ('fallback-unavailable','stream-invalid')
        assert record['result']=='error' and record['usage']['error']
        assert (work/'result.py').exists()
        return
    assert record['tokens']==400530,record
    assert record['in']==397684 and record['cached']==385920
    assert record['out']==2846 and record['reasoning']==927
    if budget<400530 or resume=='interrupted':
        assert record['result']=='stopped','A passed check cannot waive a reached worker cap'
        assert record['stop'] and (work/'result.py').exists(),'Preserve completed work and cap evidence'
    else:
        assert record['result']=='pass' and not record['overCap']
