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

    It 'sends what failed with mentions, and keeps it out of the output' {
        'failed while signing in to Jira (HTTP 401)' | Set-Content $messagePath

        & $scriptPath -MessagePath $messagePath | Should -Be 'Finished.'

        $sent.Card.body[0].text | Should -Be '🚨 Secret alert tickets failed'
        $expected = '<at>A</at>, <at>B</at> please check pipeline **Workflow failed while signing in to Jira (HTTP 401)**'
        $sent.Card.body[1].text.StartsWith($expected) | Should -BeTrue
        $sent.Card.msteams.entities.mentioned.id | Should -Be @('a', 'b')
    }

    It 'reports a failure that left no file' {
        & $scriptPath -MessagePath $messagePath | Should -Be 'Finished.'

        $sent.Card.body[1].text | Should -BeLike '*failed before the script started, or ran out of time*'
    }

    It 'mentions nobody when TEAMS_MENTIONS is empty' {
        $env:TEAMS_MENTIONS = '@()'

        & $scriptPath -MessagePath $messagePath | Should -Be 'Finished.'

        $sent.Card.msteams.entities | Should -BeNullOrEmpty
    }

    It 'fails without the error text when TEAMS_MENTIONS is broken' {
        $env:TEAMS_MENTIONS = '@(@{id = '

        & $scriptPath -MessagePath $messagePath | Should -Be 'Failed.'
    }

    It 'fails without the error text when Teams does not take the message' {
        Mock Invoke-WebRequest { throw 'raw error' }

        & $scriptPath -MessagePath $messagePath | Should -Be 'Failed.'

        $LASTEXITCODE | Should -Be 1
    }

    It 'only warns without a webhook' {
        $env:TEAMS_WEBHOOK_URL = $null

        & $scriptPath -MessagePath $messagePath | Should -BeLike '::warning::*'

        Should -Invoke Invoke-WebRequest -Times 0
    }
}
