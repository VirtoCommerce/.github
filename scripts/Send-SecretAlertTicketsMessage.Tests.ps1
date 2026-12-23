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

    It 'never runs code in TEAMS_MENTIONS: <mentions>' -ForEach @(
        @{ mentions = '@(@{id = (New-Item "MARKER"); name = "x"})' }
        @{ mentions = '@(@{id = "$(New-Item "MARKER")"; name = "x"})' }
        @{ mentions = 'New-Item "MARKER"' }
    ) {
        $marker = Join-Path $TestDrive 'marker'
        $env:TEAMS_MENTIONS = $mentions.Replace('MARKER', $marker)

        & $scriptPath -MessagePath $messagePath -Failed | Should -Be @('Nobody mentioned: TEAMS_MENTIONS has no readable entry.', 'Finished.')

        Test-Path $marker | Should -BeFalse
        $sent.Card.msteams.entities | Should -BeNullOrEmpty
    }

    It 'still sends a failure when TEAMS_MENTIONS is "<mentions>"' -ForEach @(@{ mentions = '' }, @{ mentions = '@()' }, @{ mentions = '@{name = "A"}' }) {
        $env:TEAMS_MENTIONS = $mentions

        & $scriptPath -MessagePath $messagePath -Failed | Should -Contain 'Finished.'

        $sent.Card.body[1].text | Should -BeLike 'Please check pipeline*'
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
