# Run: Invoke-Pester ./scripts/Send-SecretAlertTicketsMessage.Tests.ps1

Describe 'Send-SecretAlertTicketsMessage' {
    BeforeEach {
        $savedEnvironment = @{}
        foreach ($name in 'TEAMS_WEBHOOK_URL', 'TEAMS_MENTIONS', 'GITHUB_WORKFLOW', 'GITHUB_RUN_ID', 'GITHUB_REPOSITORY') {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }
        $env:TEAMS_WEBHOOK_URL = 'https://example.invalid'
        $env:TEAMS_MENTIONS = '@(@{id = "a"; name = "A"}, @{id = "b"; name = "B"})'
        $env:GITHUB_WORKFLOW = 'Workflow'
        $env:GITHUB_RUN_ID = '1'
        $env:GITHUB_REPOSITORY = 'org/repo'

        $scriptPath = Join-Path $PSScriptRoot 'Send-SecretAlertTicketsMessage.ps1'
        $messagePath = Join-Path $TestDrive "$([guid]::NewGuid()).txt"
        $sent = @{}
        Mock Invoke-WebRequest {
            $sent.Card = ($Body | ConvertFrom-Json -Depth 10).attachments[0].content
            [pscustomobject]@{ StatusCode = 202; Content = '' }
        }
    }

    AfterEach {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name])
        }
    }

    It 'sends nothing after an ordinary successful run' {
        & $scriptPath -MessagePath $messagePath | Should -Be 'Nothing to send.'

        Should -Invoke Invoke-WebRequest -Times 0
    }

    It 'sends the weekly message without an alarm or mentions' {
        'The job is running' | Set-Content $messagePath

        & $scriptPath -MessagePath $messagePath | Should -Be 'Finished.'

        $sent.Card.body[0].text | Should -Be 'The job is running'
        $sent.Card.msteams.entities | Should -BeNullOrEmpty
    }

    It 'sends what failed as an alarm with mentions, and keeps it out of the output' {
        'Failed while doing something' | Set-Content $messagePath

        & $scriptPath -MessagePath $messagePath -Failed | Should -Be 'Finished.'

        $sent.Card.body[0].text | Should -Be '🚨 Failed while doing something'
        $sent.Card.msteams.entities.mentioned.id | Should -Be @('a', 'b')
    }

    It 'reports a failure that left no message' {
        & $scriptPath -MessagePath $messagePath -Failed | Should -Be 'Finished.'

        $sent.Card.body[0].text | Should -BeLike '*before the script started, or it ran out of time'
    }

    It 'mentions one person, or nobody: <mentions>' -ForEach @(
        @{ mentions = '@(@{id = "a"; name = "A"})'; ids = @('a') }
        @{ mentions = '@()'; ids = @() }
    ) {
        $env:TEAMS_MENTIONS = $mentions

        & $scriptPath -MessagePath $messagePath -Failed | Should -Be 'Finished.'

        @($sent.Card.msteams.entities.mentioned.id | Where-Object { $_ }) | Should -Be $ids
    }

    It 'fails without the error text when TEAMS_MENTIONS is broken' {
        $env:TEAMS_MENTIONS = '@(@{id = '

        & $scriptPath -MessagePath $messagePath -Failed | Should -Be 'Failed.'
    }

    It 'fails without the error text when Teams does not take the message' {
        Mock Invoke-WebRequest { throw 'raw error' }

        & $scriptPath -MessagePath $messagePath -Failed | Should -Be 'Failed.'

        $LASTEXITCODE | Should -Be 1
    }

    It 'only warns without a webhook' {
        $env:TEAMS_WEBHOOK_URL = $null

        & $scriptPath -MessagePath $messagePath -Failed | Should -BeLike '::warning::*'

        Should -Invoke Invoke-WebRequest -Times 0
    }
}
