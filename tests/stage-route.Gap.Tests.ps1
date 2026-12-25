#requires -Version 7.0
Describe 'stage route behavior' {
    BeforeAll {
        $script:routePath = Join-Path $PSScriptRoot '..\bin\stage-route.ps1'
        $script:configPath = Join-Path ([IO.Path]::GetTempPath()) 'stage-route-test-settings.json'
        $settings = @{
            stageRoutes = @{
                production = @{
                    deploy = @(
                        @{ worker = 'worker-1'; model = 'model-a'; effort = 'medium' }
                        @{ worker = 'worker-2'; model = 'model-b'; effort = 'high' }
                    )
                }
            }
        }
        $settings | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:configPath
    }

    AfterAll {
        Remove-Item -LiteralPath $script:configPath -Force -ErrorAction SilentlyContinue
    }

    It 'returns the first route as compact JSON' {
        $routeJson = & pwsh -NoProfile -File $script:routePath -Stage production -Kind deploy -ConfigPath $script:configPath 2>&1

        $LASTEXITCODE | Should -Be 0
        ($routeJson | ConvertFrom-Json).stage | Should -Be 'production'
        ($routeJson | ConvertFrom-Json).worker | Should -Be 'worker-1'
        ($routeJson | ConvertFrom-Json).rank | Should -Be 1
    }

    It 'rejects an empty kind with the required message' {
        $emptyKindMessage = & pwsh -NoProfile -File $script:routePath -Stage production -Kind '' -ConfigPath $script:configPath 2>&1

        $LASTEXITCODE | Should -Be 2
        $emptyKindMessage | Should -Be 'empty Kind (kind required)'
    }

    It 'returns the next ranked route after skipping a worker' {
        $skippedRouteJson = & pwsh -NoProfile -File $script:routePath -Stage production -Kind deploy -ConfigPath $script:configPath -Out worker-1 2>&1

        $LASTEXITCODE | Should -Be 0
        ($skippedRouteJson | ConvertFrom-Json).worker | Should -Be 'worker-2'
        ($skippedRouteJson | ConvertFrom-Json).rank | Should -Be 2
    }

    It 'rejects an unknown stage with its exit code and message' {
        $unknownStageMessage = & pwsh -NoProfile -File $script:routePath -Stage staging -Kind deploy -ConfigPath $script:configPath 2>&1

        $LASTEXITCODE | Should -Be 2
        $unknownStageMessage | Should -Be 'bad stage (unknown stage)'
    }
}
