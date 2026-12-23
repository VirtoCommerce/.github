# Run: Invoke-Pester ./actions/publish-teams-webhook-notification/scripts/post-teams-notification.Tests.ps1

Describe 'post-teams-notification' {
    BeforeEach {
        $sent = @{}
        Mock Invoke-WebRequest {
            $sent.Card = ($Body | ConvertFrom-Json -Depth 10).attachments[0].content
            [pscustomobject]@{ StatusCode = 202; Content = '' }
        }
        $message = @{
            teamsWebhookUrl = 'https://example.invalid'
            title           = 'Title'
            workflowName    = 'Workflow'
            buildId         = '1'
            githubRepo      = 'org/repo'
        }
        $scriptPath = Join-Path $PSScriptRoot 'post-teams-notification.ps1'
    }

    It 'asks the mentioned people to check' {
        & $scriptPath @message -mentions @{ id = 'a'; name = 'A' }, @{ id = 'b'; name = 'B' }

        $sent.Card.body[0].text | Should -Be '🚨 Title'
        $sent.Card.body[0].color | Should -Be 'Attention'
        $sent.Card.body[1].text | Should -BeLike '<at>A</at>, <at>B</at> please check pipeline `*`*Workflow`*`* - Run*'
        $sent.Card.msteams.entities.mentioned.id | Should -Be @('a', 'b')
    }

    It 'works without mentions' {
        & $scriptPath @message -mentions @()

        $sent.Card.body[1].text | Should -BeLike 'Please check pipeline `*`*Workflow`*`* - Run*'
        $sent.Card.msteams.entities | Should -BeNullOrEmpty
    }

    It 'has a neutral style without the alarm' {
        & $scriptPath @message -neutral

        $sent.Card.body[0].text | Should -Be 'Title'
        $sent.Card.body[0].color | Should -Be 'Default'
        $sent.Card.body[1].text | Should -BeLike 'Pipeline `*`*Workflow`*`* - Run*'
    }
}
