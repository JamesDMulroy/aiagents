Describe 'stage-route' {
    BeforeAll {
        $target = Join-Path $PSScriptRoot '../bin/stage-route.ps1'

        function New-Box {
            $box = Join-Path $TestDrive ([guid]::NewGuid().ToString())
            New-Item -ItemType Directory -Path $box | Out-Null
            $box
        }

        function Write-Settings {
            param($box, $settings)
            $file = Join-Path $box 'settings.json'
            $settings | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            $file
        }

        function Invoke-Route {
            param([string[]]$tokens)
            $lines = @(& pwsh -NoProfile -File $target @tokens 2>&1 | ForEach-Object { "$_" })
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($lines -join "`n") }
        }

        function New-Route {
            param([string]$worker = 'worker-a', [string]$model = 'model-a', [string]$effort = 'low')
            [ordered]@{ worker = $worker; model = $model; effort = $effort }
        }

        function New-Settings {
            param($routes)
            [ordered]@{ stageRoutes = [ordered]@{ production = $routes } }
        }
    }

    It 'returns the first route at rank 1' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings))
        $data = $reply.Text | ConvertFrom-Json
        $reply.Code | Should -Be 0; $data.rank | Should -Be 1; $data.worker | Should -Be 'worker-a'
    }

    It 'prints one compressed JSON object in the contract order' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route)) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Text.Trim() | Should -Be '{"stage":"production","kind":"code","worker":"worker-a","model":"model-a","effort":"low","rank":1}'
    }

    It 'falls back to the stage default when kind is missing' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ default = @((New-Route)) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'test', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Code | Should -Be 0; ($reply.Text | ConvertFrom-Json).worker | Should -Be 'worker-a'
    }

    It 'skips an Out worker and returns rank 2' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings), '-Out', 'worker-a')
        $data = $reply.Text | ConvertFrom-Json
        $reply.Code | Should -Be 0; $data.worker | Should -Be 'worker-b'; $data.rank | Should -Be 2
    }

    It 'skips a Not worker' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings), '-Not', 'worker-a')
        ($reply.Text | ConvertFrom-Json).worker | Should -Be 'worker-b'
    }

    It 'skips two workers from Out' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high'), (New-Route 'worker-c' 'model-a' 'medium')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings), '-Out', 'worker-a,worker-b')
        ($reply.Text | ConvertFrom-Json).worker | Should -Be 'worker-c'
    }

    It 'ignores case in Out' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings), '-Out', 'WORKER-A')
        ($reply.Text | ConvertFrom-Json).worker | Should -Be 'worker-b'
    }

    It 'returns 3 when every route is skipped and names the workers' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @((New-Route), (New-Route 'worker-b' 'model-a' 'high')) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings), '-Out', 'worker-a,worker-b')
        $reply.Code | Should -Be 3; $reply.Text | Should -Match '^no worker left'; $reply.Text | Should -Match 'worker-a'; $reply.Text | Should -Match 'worker-b'
    }

    It 'rejects an unknown stage' {
        $box = New-Box; $settings = New-Settings ([ordered]@{ code = @((New-Route)) })
        $reply = Invoke-Route @('-Stage', 'unknown', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'bad stage'
    }

    It 'rejects an empty kind' {
        $box = New-Box; $settings = New-Settings ([ordered]@{ code = @((New-Route)) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', '', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'kind required'
    }

    It 'reports a missing settings file' {
        $box = New-Box
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Join-Path $box 'missing.json'))
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'settings file not found'
    }

    It 'reports missing stageRoutes' {
        $box = New-Box; $file = Join-Path $box 'settings.json'
        [ordered]@{ other = 'value' } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', $file)
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'Missing setting: stageRoutes'
    }

    It 'reports when neither kind nor default has a route' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ test = @((New-Route)) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'no route for code'
    }

    It 'reports a route without model' {
        $box = New-Box
        $settings = New-Settings ([ordered]@{ code = @([ordered]@{ worker = 'worker-a'; effort = 'low' }) })
        $reply = Invoke-Route @('-Stage', 'production', '-Kind', 'code', '-ConfigPath', (Write-Settings $box $settings))
        $reply.Code | Should -Be 2; $reply.Text | Should -Match 'bad route'
    }
}
