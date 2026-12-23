# Run: Invoke-Pester ./scripts/Publish-SecretAlertTickets.Tests.ps1
# Every HTTP call is mocked. This repository is public: only invented repository names here, never real alerts.

BeforeAll {
    $script:scriptPath = Join-Path $PSScriptRoot 'Publish-SecretAlertTickets.ps1'

    # An alert as GitHub returns it. The repository's id is its name unless given, so the ids in the tickets stay
    # readable: "repo-a#1".
    function New-Alert([string] $Repository, [int] $Number, [string] $Validity, [bool] $Private = $false, [string] $RepositoryId = $Repository) {
        [pscustomobject]@{
            number     = $Number
            validity   = $Validity
            html_url   = "https://github.com/VirtoCommerce/$Repository/security/secret-scanning/$Number"
            repository = [pscustomobject]@{ id = $RepositoryId; name = $Repository; private = $Private }
        }
    }

    # A ticket as the Jira search returns it. $StatusCategory: new, indeterminate (in progress) or done.
    function New-Ticket([string] $Key, [string] $StatusCategory, [string[]] $Alerts) {
        $status = [pscustomobject]@{ statusCategory = [pscustomobject]@{ key = $StatusCategory } }
        $state = [pscustomobject]@{ alerts = $Alerts }
        [pscustomobject]@{
            key        = $Key
            fields     = [pscustomobject]@{ status = $status }
            properties = [pscustomobject]@{ 'secret-alerts' = $state }
        }
    }

    # An entry of a ticket's changelog. 'me' is the account of the script.
    function New-Change([string] $Field, [string] $By) {
        [pscustomobject]@{
            author = [pscustomobject]@{ accountId = $By }
            items  = @([pscustomobject]@{ fieldId = $Field })
        }
    }

    # What Invoke-RestMethod throws for an HTTP error; $Message is the body of the answer.
    function New-HttpError([int] $Status, [string] $Message) {
        $response = [System.Net.Http.HttpResponseMessage]::new($Status)
        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new($Message, $response)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Http', 'InvalidOperation', $null)
        $record.ErrorDetails = $Message
        $record
    }

    # The rows of the ticket's table as text, without the header.
    function Get-TableRows($Content) {
        $table = @($Content | Where-Object { $_.type -eq 'table' })[0]
        $rows = $table.content | Select-Object -Skip 1
        foreach ($row in $rows) {
            $cells = foreach ($cell in $row.content) {
                $cell.content[0].content.text -join ''
            }
            $cells -join ' | '
        }
    }
}

Describe 'Publish-SecretAlertTickets' {
    BeforeEach {
        $script:savedEnvironment = @{}
        foreach ($name in 'GH_TOKEN', 'JIRA_USER', 'JIRA_TOKEN', 'GITHUB_ACTIONS') {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }
        $env:GH_TOKEN = $env:JIRA_USER = $env:JIRA_TOKEN = 'dummy'
        $env:GITHUB_ACTIONS = $null

        # What the mocked services hold, and what was written to them. Not $script: variables: a mock called by the
        # script under test would look for them in that script's scope.
        $fake = @{}
        $fake.alerts = @()
        $fake.genericAlerts = @()
        $fake.tickets = @()
        $fake.changelog = @()
        $fake.sprints = @([pscustomobject]@{ id = 77; originBoardId = 126 })
        $fake.repositories = @{}
        $fake.writes = [System.Collections.Generic.List[object]]::new()
        $script:messagePath = Join-Path $TestDrive "$([guid]::NewGuid()).txt"

        # Anything not listed here must fail the test, not reach the network.
        Mock Invoke-RestMethod { throw "Unexpected call: $Method $Uri" }
        Mock Invoke-RestMethod {
            if ("$Uri" -like '*secret_type=*rsa_private_key*') {
                $fake.genericAlerts
            }
            else {
                $fake.alerts
            }
        } -ParameterFilter { "$Uri" -like 'https://api.github.com/orgs/*/secret-scanning/alerts*' }
        Mock Invoke-RestMethod {
            [pscustomobject]@{ issues = $fake.tickets }
        } -ParameterFilter { "$Uri" -like '*/rest/api/3/search/jql' }
        Mock Invoke-RestMethod {
            [pscustomobject]@{ values = $fake.sprints }
        } -ParameterFilter { "$Uri" -like '*/rest/agile/1.0/board/126/sprint*' }
        Mock Invoke-RestMethod {
            [pscustomobject]@{ accountId = 'me' }
        } -ParameterFilter { "$Uri" -like '*/rest/api/3/myself' }
        Mock Invoke-RestMethod {
            [pscustomobject]@{ values = $fake.changelog; isLast = $true }
        } -ParameterFilter { "$Uri" -like '*/changelog*' }
        Mock Invoke-RestMethod {
            $write = [pscustomobject]@{
                Method = "$Method"
                Path   = ([uri] "$Uri").AbsolutePath
                Body   = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -Depth 100
            }
            $fake.writes.Add($write)
            [pscustomobject]@{ key = 'VCST-900' }
        } -ParameterFilter { "$Uri" -match '/rest/api/3/issue(/VCST-\d+(/comment|/properties/secret-alerts)?)?$' }
    }

    AfterEach {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name])
        }
    }

    Context 'New ticket' {
        It 'creates one High ticket for the reviewer in the active sprint' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')

            & $scriptPath

            $fake.writes.Count | Should -Be 1
            $fake.writes[0].Method | Should -Be 'Post'
            $fake.writes[0].Path | Should -Be '/rest/api/3/issue'
            $fields = $fake.writes[0].Body.fields
            $fields.project.key | Should -Be 'VCST'
            $fields.issuetype.name | Should -Be 'Task'
            $fields.priority.name | Should -Be 'High'
            $fields.assignee.accountId | Should -Be '557058:b292f113-edff-4938-8838-268a331f7548'
            $fields.labels | Should -Be @('secret-alerts')
            $fields.summary | Should -Not -BeLike '*wave*'
            $fields.customfield_10021 | Should -Be 77
            $fake.writes[0].Body.properties[0].key | Should -Be 'secret-alerts'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1')
        }

        It 'puts repositories with active keys first, one row each' {
            $fake.alerts = @(
                (New-Alert 'repo-e' 9 'unknown'), (New-Alert 'repo-d' 8 'unknown'), (New-Alert 'repo-c' 7 'unknown'),
                (New-Alert 'repo-b' 6 'active'),
                (New-Alert 'repo-a' 5 'unknown'), (New-Alert 'repo-a' 4 'active'), (New-Alert 'repo-a' 3 'active')
            )

            & $scriptPath

            Get-TableRows $fake.writes[0].Body.fields.description.content | Should -Be @(
                'repo-a | 2 (#3, #4) | 1 (#5) | To do'
                'repo-b | 1 (#6) | 0 | To do'
                'repo-c | 0 | 1 (#7) | To do'
                'repo-d | 0 | 1 (#8) | To do'
                'repo-e | 0 | 1 (#9) | To do'
            )
        }

        It 'links one alert directly and several through the filtered list' {
            $fake.alerts = @(
                (New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-a' 2 'active'), (New-Alert 'repo-a' 3 'unknown')
                (New-Alert 'repo-b' 4 'unknown'), (New-Alert 'repo-b' 5 'unknown')
            )

            & $scriptPath

            $json = $fake.writes[0].Body.fields.description | ConvertTo-Json -Depth 100
            $organizationUrl = 'https://github.com/VirtoCommerce'
            $json.Contains("$organizationUrl/repo-a/security/secret-scanning?query=is%3Aopen+validity%3Aactive") | Should -BeTrue
            $json.Contains("$organizationUrl/repo-a/security/secret-scanning/3`"") | Should -BeTrue
            $json.Contains("$organizationUrl/repo-b/security/secret-scanning?query=is%3Aopen+validity%3Aunknown") | Should -BeTrue
        }

        It 'shows the count and the first 20 numbers of many alerts' {
            $fake.alerts = @(1..25 | ForEach-Object { New-Alert 'repo-a' $_ 'unknown' })

            & $scriptPath

            Get-TableRows $fake.writes[0].Body.fields.description.content | Should -BeLike 'repo-a | 0 | 25 (#1, *, #20, ...) | To do'
            $fake.writes[0].Body.properties[0].value.alerts | Should -HaveCount 25
        }

        It 'leaves out inactive alerts and private repositories' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-a' 2 'inactive'), (New-Alert 'repo-p' 3 'active' $true))

            & $scriptPath

            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1')
        }

        It 'reports an alert without a validity as not checked' {
            $fake.alerts = @(New-Alert 'repo-a' 1 $null)

            & $scriptPath

            Get-TableRows $fake.writes[0].Body.fields.description.content | Should -Be @('repo-a | 0 | 1 (#1) | To do')
        }

        It 'reports alerts of generic patterns too' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            $fake.genericAlerts = @(New-Alert 'repo-a' 2 'unknown')

            & $scriptPath

            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1', 'repo-a#2')
        }

        It 'reads every page of alerts' {
            # Invoke-RestMethod -FollowRelLink returns one array per page.
            Mock Invoke-RestMethod {
                , @(New-Alert 'repo-a' 1 'active')
                , @(New-Alert 'repo-b' 2 'active')
            } -ParameterFilter {
                $FollowRelLink -and "$Uri" -like '*/orgs/*/secret-scanning/alerts*' -and "$Uri" -notlike '*secret_type=*'
            }

            & $scriptPath

            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1', 'repo-b#2')
        }

        It 'splits more than 20 repositories into several tickets, active keys first' {
            $fake.alerts = @(
                1..25 | ForEach-Object { New-Alert "repo-$_" $_ 'unknown' }
                New-Alert 'repo-z' 99 'active'
            )

            & $scriptPath

            $fake.writes.Count | Should -Be 2
            $rows = Get-TableRows $fake.writes[0].Body.fields.description.content
            $rows | Should -HaveCount 20
            $rows[0] | Should -BeLike 'repo-z |*'
            Get-TableRows $fake.writes[1].Body.fields.description.content | Should -HaveCount 6
            $fake.writes[0].Body.fields.summary | Should -BeLike '*, wave 1 of 2'
            $fake.writes[1].Body.fields.summary | Should -BeLike '*, wave 2 of 2'
            @($fake.writes.Body.properties.value.alerts | Sort-Object -Unique).Count | Should -Be 26
        }

        It 'uses the sprint of the board itself, not one it shows from another board' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            $fake.sprints = @([pscustomobject]@{ id = 11; originBoardId = 5 }, [pscustomobject]@{ id = 77; originBoardId = 126 })

            & $scriptPath

            $fake.writes[0].Body.fields.customfield_10021 | Should -Be 77
        }

        It 'creates the ticket without a sprint between two sprints' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            $fake.sprints = @()

            & $scriptPath

            $fake.writes[0].Body.fields.PSObject.Properties.Name | Should -Not -Contain 'customfield_10021'
        }

        It 'changes nothing without alerts to report' {
            $fake.alerts = @(New-Alert 'repo-a' 2 'inactive')

            & $scriptPath

            $fake.writes.Count | Should -Be 0
        }
    }

    Context 'Open tickets' {
        It 'changes nothing on a second run with no new alerts' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @((New-Ticket 'VCST-2' 'new' @('repo-a#1')), (New-Ticket 'VCST-1' 'indeterminate' @('repo-b#2')))

            & $scriptPath

            $fake.writes.Count | Should -Be 0
        }

        It 'adds a new alert to a ticket that is not started, without the alerts closed since' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1', 'repo-c#9'))

            & $scriptPath

            $fake.writes.Count | Should -Be 1
            $fake.writes[0].Method | Should -Be 'Put'
            $fake.writes[0].Path | Should -Be '/rest/api/3/issue/VCST-1'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1', 'repo-b#2')
            Get-TableRows $fake.writes[0].Body.fields.description.content | Should -HaveCount 2
            $fake.writes[0].Body.fields.PSObject.Properties.Name | Sort-Object | Should -Be @('description', 'summary')
        }

        It 'comments the new alerts when somebody else edited the description' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            $fake.changelog = @(New-Change 'description' -By 'reviewer')

            & $scriptPath

            $fake.writes.Path | Should -Be @('/rest/api/3/issue/VCST-1/comment', '/rest/api/3/issue/VCST-1/properties/secret-alerts')
            Get-TableRows $fake.writes[0].Body.body.content | Should -Be @('repo-b | 0 | 1 (#2) | To do')
            $fake.writes[1].Body.alerts | Should -Be @('repo-a#1', 'repo-b#2')
        }

        It 'rewrites the description after its own edits and other fields'' changes' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            $fake.changelog = @(
                (New-Change 'description' -By 'me')
                (New-Change 'assignee' -By 'reviewer')
            )

            & $scriptPath

            $fake.writes[0].Method | Should -Be 'Put'
        }

        It 'keeps a summary that somebody else edited' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            $fake.changelog = @(New-Change 'summary' -By 'reviewer')

            & $scriptPath

            $fake.writes[0].Body.fields.PSObject.Properties.Name | Should -Be 'description'
        }

        It 'does not take a change without an author for an edit' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            $fake.changelog = @([pscustomobject]@{ items = @([pscustomobject]@{ fieldId = 'description' }) })

            & $scriptPath

            $fake.writes[0].Method | Should -Be 'Put'
        }

        It 'finds an edit on the second page of the changelog' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            Mock Invoke-RestMethod {
                $second = "$Uri" -like '*startAt=1&*'
                [pscustomobject]@{
                    values = @(New-Change ($second ? 'description' : 'status') -By 'reviewer')
                    isLast = $second
                }
            } -ParameterFilter { "$Uri" -like '*/changelog*' }

            & $scriptPath

            $fake.writes[0].Path | Should -BeLike '*/comment'
        }

        It 'does not repeat alerts of a ticket on the second search page' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'active'))
            Mock Invoke-RestMethod {
                if ([Text.Encoding]::UTF8.GetString($Body) -like '*"nextPageToken":"page2"*') {
                    [pscustomobject]@{ issues = @(New-Ticket 'VCST-1' 'indeterminate' @('repo-b#2')) }
                }
                else {
                    [pscustomobject]@{
                        issues        = @(New-Ticket 'VCST-2' 'indeterminate' @('repo-a#1'))
                        nextPageToken = 'page2'
                    }
                }
            } -ParameterFilter { "$Uri" -like '*/rest/api/3/search/jql' }

            & $scriptPath

            $fake.writes.Count | Should -Be 0
        }

        It 'adds new alerts to the ticket that is not started, though a newer one is in progress' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'), (New-Alert 'repo-c' 3 'unknown'))
            $fake.tickets = @((New-Ticket 'VCST-2' 'indeterminate' @('repo-a#1')), (New-Ticket 'VCST-1' 'new' @('repo-b#2')))

            & $scriptPath

            $fake.writes.Path | Should -Be '/rest/api/3/issue/VCST-1'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-b#2', 'repo-c#3')
        }

        It 'puts a new alert in a new ticket when the one not started is full' {
            $fake.alerts = @(1..21 | ForEach-Object { New-Alert "repo-$_" $_ 'unknown' })
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @(1..20 | ForEach-Object { "repo-$_#$_" }))

            & $scriptPath

            $fake.writes.Path | Should -Be '/rest/api/3/issue'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-21#21')
        }

        It 'keeps the wave in the title of a rewritten ticket' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $ticket = New-Ticket 'VCST-1' 'new' @('repo-a#1')
            $ticket.properties.'secret-alerts' | Add-Member wave '2 of 2'
            $fake.tickets = @($ticket)

            & $scriptPath

            $fake.writes[0].Body.fields.summary | Should -BeLike '*, wave 2 of 2'
            $fake.writes[0].Body.properties[0].value.wave | Should -Be '2 of 2'
        }

        It 'does not repeat the alerts of a renamed repository' {
            $fake.alerts = @(New-Alert 'repo-renamed' 1 'active' -RepositoryId '1001')
            $fake.tickets = @(New-Ticket 'VCST-1' 'indeterminate' @('1001#1'))

            & $scriptPath

            $fake.writes.Count | Should -Be 0
        }

        It 'stops on an expired token instead of finding no tickets' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            Mock Invoke-RestMethod {
                throw (New-HttpError 401 'Unauthorized')
            } -ParameterFilter { "$Uri" -like '*/rest/api/3/myself' }

            { & $scriptPath -MessagePath $messagePath } | Should -Throw

            $fake.writes.Count | Should -Be 0
            Get-Content -Raw $messagePath | Should -Match 'failed while signing in to Jira \(HTTP 401\)'
        }

        It 'puts a new alert in a new ticket when the current one is in progress' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-a' 2 'active'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'indeterminate' @('repo-a#1'))

            & $scriptPath

            $fake.writes.Count | Should -Be 1
            $fake.writes[0].Path | Should -Be '/rest/api/3/issue'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#2')
        }

        It 'puts alerts of a closed ticket that are still open in the next ticket' {
            # The search returns open tickets only, so a closed one is simply absent.
            $fake.alerts = @(New-Alert 'repo-a' 1 'unknown')

            & $scriptPath

            $fake.writes[0].Path | Should -Be '/rest/api/3/issue'
            $fake.writes[0].Body.properties[0].value.alerts | Should -Be @('repo-a#1')
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
                "$Uri" -like '*/search/jql' -and [Text.Encoding]::UTF8.GetString($Body) -like '*project = VCST AND labels = \"secret-alerts\" AND statusCategory != Done*'
            }
        }

        It 'fails rather than repeating alerts when a ticket lost its list' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            $ticket = New-Ticket 'VCST-1' 'indeterminate' @()
            $ticket.properties = [pscustomobject]@{}
            $fake.tickets = @($ticket)

            { & $scriptPath -MessagePath $messagePath } | Should -Throw '*VCST-1*'
            $fake.writes.Count | Should -Be 0
            Get-Content -Raw $messagePath | Should -Match 'remove the label or close it'
            Get-Content -Raw $messagePath | Should -Not -Match 'VCST-1'
        }
    }

    Context 'Dry run' {
        It 'prints the ticket and changes nothing' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))

            $output = (& $scriptPath -DryRun 6>&1 | Out-String)

            $fake.writes.Count | Should -Be 0
            $output | Should -Match 'repo-a'
            $output | Should -Match 'repo-b'
            $output | Should -Match 'High'
        }

        It 'changes nothing in an open ticket (description edited: <edited>)' -ForEach @(@{ edited = $false }, @{ edited = $true }) {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'unknown'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            if ($edited) {
                $fake.changelog = @(New-Change 'description' -By 'reviewer')
            }

            $output = (& $scriptPath -DryRun 6>&1 | Out-String)

            $fake.writes.Count | Should -Be 0
            $output | Should -Match ($edited ? 'comment on VCST-1' : 'rewrite VCST-1')
        }

        It 'works without Jira access' {
            $fake.alerts = @(New-Alert 'repo-a' 1 'active')
            $env:JIRA_USER = $env:JIRA_TOKEN = $null

            & $scriptPath -DryRun 6>&1 | Out-String | Should -Match 'repo-a'

            Should -Invoke Invoke-RestMethod -Times 0 -ParameterFilter { "$Uri" -like '*atlassian.net*' }
        }

        It 'refuses to run in GitHub Actions, where the log is public' {
            $env:GITHUB_ACTIONS = 'true'

            { & $scriptPath -DryRun } | Should -Throw '*public*'
        }
    }

    Context 'Teams message' {
        It 'writes the number of covered repositories, without archived ones' {
            $fake.repositories = @{ 'repo-a' = 200; 'repo-b' = 404; 'repo-c' = 200; 'repo-d' = 403 }
            Mock Invoke-RestMethod {
                foreach ($name in $fake.repositories.Keys) {
                    [pscustomobject]@{ name = $name; archived = $false }
                }
                [pscustomobject]@{ name = 'old'; archived = $true }
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/orgs/*/repos?type=public*' }
            Mock Invoke-RestMethod {
                $status = $fake.repositories[([uri] "$Uri").Segments[3].TrimEnd('/')]
                if ($status -eq 403) {
                    throw (New-HttpError 403 'Resource not accessible by integration')
                }
                if ($status -ne 200) {
                    throw (New-HttpError $status 'Secret scanning is disabled on this repository.')
                }
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/repos/*' }

            & $scriptPath -Weekly -MessagePath $messagePath

            Get-Content -Raw $messagePath | Should -Match '2 of 4 public repositories'
            # The daily and the weekly requests: open alerts only, key values hidden.
            Should -Invoke Invoke-RestMethod -Times 6 -Exactly -ParameterFilter { "$Uri" -like '*/secret-scanning/alerts?*' }
            Should -Invoke Invoke-RestMethod -Times 6 -Exactly -ParameterFilter { "$Uri" -like '*/secret-scanning/alerts?state=open&hide_secret=true&*' }
        }

        It 'fails when no repository is covered' {
            Mock Invoke-RestMethod {
                [pscustomobject]@{ name = 'repo-a'; archived = $false }
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/orgs/*/repos?type=public*' }
            Mock Invoke-RestMethod {
                throw (New-HttpError 404 'Not Found')
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/repos/*' }

            { & $scriptPath -Weekly -MessagePath $messagePath } | Should -Throw

            Get-Content -Raw $messagePath | Should -Match 'failed while counting'
        }

        It 'refuses -Weekly without -MessagePath before any call' {
            { & $scriptPath -Weekly } | Should -Throw '*MessagePath*'

            Should -Invoke Invoke-RestMethod -Times 0
        }

        It 'comments before it saves the list, so that a failure loses no alerts' {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'active'))
            $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            $fake.changelog = @(New-Change 'description' -By 'reviewer')
            Mock Invoke-RestMethod {
                throw (New-HttpError 500 'raw error')
            } -ParameterFilter { "$Uri" -like '*/properties/secret-alerts' }

            { & $scriptPath -MessagePath $messagePath } | Should -Throw

            $fake.writes.Path | Should -Be '/rest/api/3/issue/VCST-1/comment'
            Get-Content -Raw $messagePath | Should -Match 'saving the list of alerts after commenting'
        }

        It 'names the write that failed: <expected>' -ForEach @(
            @{ tickets = $false; expected = 'creating the Jira ticket' }
            @{ tickets = $true; expected = 'updating the Jira ticket' }
        ) {
            $fake.alerts = @((New-Alert 'repo-a' 1 'active'), (New-Alert 'repo-b' 2 'active'))
            if ($tickets) {
                $fake.tickets = @(New-Ticket 'VCST-1' 'new' @('repo-a#1'))
            }
            Mock Invoke-RestMethod {
                throw (New-HttpError 400 'raw error about repo-a')
            } -ParameterFilter { "$Uri" -match '/rest/api/3/issue(/VCST-1)?$' }

            { & $scriptPath -MessagePath $messagePath } | Should -Throw

            Get-Content -Raw $messagePath | Should -Match "failed while $expected \(HTTP 400\)"
        }

        It 'does not take a rate limit for a repository without secret scanning' {
            Mock Invoke-RestMethod {
                [pscustomobject]@{ name = 'repo-a'; archived = $false }
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/orgs/*/repos?type=public*' }
            Mock Invoke-RestMethod {
                throw (New-HttpError 403 'You have exceeded a secondary rate limit.')
            } -ParameterFilter { "$Uri" -like 'https://api.github.com/repos/*' }

            { & $scriptPath -Weekly -MessagePath $messagePath } | Should -Throw

            Get-Content -Raw $messagePath | Should -Match 'failed while counting'
        }

        It 'says what failed and the HTTP status, but not the error text' {
            Mock Invoke-RestMethod {
                throw (New-HttpError 401 'raw error about repo-a')
            } -ParameterFilter { "$Uri" -like '*/search/jql' }

            { & $scriptPath -MessagePath $messagePath } | Should -Throw

            $message = Get-Content -Raw $messagePath
            $message | Should -Match 'failed while reading Jira tickets \(HTTP 401\)'
            $message | Should -Not -Match 'repo-a'
        }

        It 'writes no message on an ordinary successful run' {
            & $scriptPath -MessagePath $messagePath

            Test-Path $messagePath | Should -BeFalse
        }
    }
}
