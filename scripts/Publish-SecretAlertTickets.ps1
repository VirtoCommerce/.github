#requires -Version 7.4
<#
.SYNOPSIS
    Reports the open GitHub secret alerts of the public repositories in Jira, one ticket per wave of repositories.

.DESCRIPTION
    Reads every open secret alert of the organization, without the key values, and keeps the ones whose key is
    active or could not be checked. Alerts that no open ticket lists yet are new:
      - no new alerts: nothing changes in Jira;
      - an open ticket is not started: it is rewritten to its alerts that are still open plus the new ones. When
        another account edited its description, the new ones come as a comment instead, so no edit is lost;
      - otherwise, or when that ticket has no room for all of them: a new ticket. Alerts of a closed ticket that are
        still open are new again, so they come back here.
    Closing an alert, or a key turning from not checked to active, does not change a ticket by itself.

    A ticket is found by its label, and the alerts it lists are kept in the issue property named after the label,
    not read back from the description, which people may edit.

    GH_TOKEN, JIRA_USER and JIRA_TOKEN come from the environment.

    The output has ticket keys, counts and raw errors, and in a dry run repository names: the workflow discards it,
    because the logs of this repository are public.

    How to read this file: Invoke-Run and Publish-Ticket are the whole flow, step by step. The functions after them come
    in the order the steps use them. The run starts at the last line, because PowerShell has to know all of them first.

.EXAMPLE
    $env:GH_TOKEN = gh auth token; ./scripts/Publish-SecretAlertTickets.ps1 -DryRun

    Prints the ticket. Needs access to the organization's secret alerts. Without JIRA_TOKEN, Jira is not read, so
    every alert counts as new.
#>
[CmdletBinding()]
param(
    # Print what would change in Jira, change nothing.
    [switch] $DryRun,

    # Also write the weekly message, with the number of repositories covered, to -MessagePath.
    [switch] $Weekly,

    # File for the title of the Teams message: the weekly one, or what failed. Has no alert details or error texts.
    [string] $MessagePath
)

$ErrorActionPreference = 'Stop'

# ---------- Settings ----------

$organization = 'VirtoCommerce'
$jiraBaseUrl = 'https://virtocommerce.atlassian.net'
$jiraProject = 'VCST'
$sprintBoardId = 126
# The Sprint field of this Jira site.
$sprintField = 'customfield_10021'
# Who reviews the secret alerts.
$assigneeAccountId = '557058:b292f113-edff-4938-8838-268a331f7548'
# Marks the tickets, and names the issue property with their alerts.
$label = 'secret-alerts'
# A wave is one ticket: more repositories than this are too many for one. Jira limits a description to 32767 characters,
# and one with 30 repositories has more as JSON.
$maxRepositoriesPerWave = 20
# GitHub lists alerts of these patterns only when they are asked for by name:
# https://docs.github.com/en/code-security/reference/secret-security/supported-secret-scanning-patterns
$genericSecretTypes = @(
    'ec_private_key', 'generic_private_key', 'http_basic_authentication_header', 'http_bearer_authentication_header'
    'mongodb_connection_string', 'mysql_connection_url', 'openssh_private_key', 'password', 'pgp_private_key'
    'postgres_connection_string', 'rsa_private_key'
)
# A stalled request fails in time to say in the message what it was.
$timeouts = @{ ConnectionTimeoutSeconds = 30; OperationTimeoutSeconds = 60 }

# What the run is doing now. When it fails, the Teams message names it: it is the only diagnosis outside a local run.
$phase = 'starting'
# The Jira account of the script, known after Connect-Jira.
$ownAccountId = ''

if ($Weekly -and -not $MessagePath) {
    throw '-Weekly needs -MessagePath.'
}
if ($DryRun -and $env:GITHUB_ACTIONS) {
    throw 'A dry run prints alert details, and the logs here are public: run it locally.'
}

# ---------- The flow ----------

# The whole run: the tickets, then once a week the message that the job is alive. Called by the last line of this file.
function Invoke-Run {
    try {
        Publish-Ticket
        if ($Weekly) {
            Write-WeeklyMessage
        }
    }
    catch {
        if ($MessagePath) {
            Write-FailureMessage $_
        }
        throw
    }
}

# Brings Jira up to date with GitHub. Called by every run.
function Publish-Ticket {
    # Step 1. Read the open alerts from GitHub.
    $alerts = @(Get-ReportableAlert)

    # Step 2. Read the open tickets of the earlier runs from Jira.
    $tickets = @(Get-OpenTicket)

    # Step 3. Keep the alerts that no open ticket lists. Most days there are none, and the run ends here.
    $newAlerts = @($alerts | Where-Object Id -NotIn $tickets.AlertIds)
    if (-not $newAlerts) {
        Write-Host "No new alerts: $($alerts.Count) to report, all in open tickets."
        return
    }

    # Step 4. Add them to a ticket nobody has started yet, if one has room.
    $ticket = Find-TicketWithRoom $tickets $alerts $newAlerts
    if ($ticket) {
        Update-JiraTicket $ticket (Get-TicketAlert $ticket $alerts $newAlerts) $newAlerts
        return
    }

    # Step 5. Otherwise create a ticket, or several when there are too many repositories for one.
    New-TicketPerWave $newAlerts
}

# ---------- Step 1: read the alerts from GitHub ----------

# Returns the open alerts to report: public repositories only, without the keys GitHub found inactive.
function Get-ReportableAlert {
    $script:phase = 'reading GitHub alerts'
    $path = "/orgs/$organization/secret-scanning/alerts?state=open&hide_secret=true&per_page=100"
    $allAlerts = @(Invoke-GitHub $path) + @(Invoke-GitHub "$path&secret_type=$($genericSecretTypes -join ',')")

    foreach ($alert in $allAlerts) {
        # Anything but "inactive" is reported, so a validity GitHub leaves out counts as not checked.
        if ($alert.repository.private -ne $false -or $alert.validity -eq 'inactive') {
            continue
        }

        [pscustomobject]@{
            # The repository's id: its name can change.
            Id         = "$($alert.repository.id)#$($alert.number)"
            Repository = "$($alert.repository.name)"
            Number     = [int] $alert.number
            Active     = $alert.validity -eq 'active'
            Url        = "$($alert.html_url)"
        }
    }
}

# Sends a GET request to GitHub and returns the items of all pages. Used for the alerts and for the weekly count.
function Invoke-GitHub([string] $Path) {
    $headers = @{
        Authorization          = "Bearer $env:GH_TOKEN"
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    # Each page comes as an array, unrolled here.
    Invoke-RestMethod -Uri "https://api.github.com$Path" -Headers $headers -FollowRelLink @timeouts |
        ForEach-Object { $_ }
}

# ---------- Step 2: read the open tickets from Jira ----------

# Returns the open tickets of this script, the newest first, with the alerts each one lists.
# A dry run without a Jira token gets none, so it shows every alert as new.
function Get-OpenTicket {
    if ($DryRun -and -not $env:JIRA_TOKEN) {
        return
    }
    Connect-Jira

    $script:phase = 'reading Jira tickets'
    $query = @{
        jql        = "project = $jiraProject AND labels = `"$label`" AND statusCategory != Done ORDER BY created DESC"
        fields     = @('status')
        properties = @($label)
        maxResults = 100
    }
    do {
        $page = Invoke-Jira Post '/rest/api/3/search/jql' $query
        foreach ($issue in $page.issues) {
            ConvertTo-Ticket $issue
        }
        $query.nextPageToken = $page.nextPageToken
    } while ($page.nextPageToken)
}

# Signs in to Jira. Called before the search, because with an expired token the search finds no tickets instead of
# failing, and every alert would be reported again.
function Connect-Jira {
    $script:phase = 'signing in to Jira'
    $script:ownAccountId = (Invoke-Jira Get '/rest/api/3/myself').accountId
}

# Turns an issue of the search into a ticket: what the steps need to know about it.
function ConvertTo-Ticket($Issue) {
    $state = $Issue.properties.$label
    $alertIds = @($state.alerts | Where-Object { $_ })

    # Without its list, its alerts would be reported a second time. A cloned ticket has the label but not the list.
    if (-not $alertIds) {
        $problem = "the label $label but no list of alerts"
        $script:phase = "checking the open Jira tickets: one has $problem, remove the label or close it"
        throw "$($Issue.key) has ${problem}: remove the label or close it."
    }

    [pscustomobject]@{
        Key        = $Issue.key
        NotStarted = $Issue.fields.status.statusCategory.key -eq 'new'
        AlertIds   = $alertIds
        Wave       = "$($state.wave)"
    }
}

# Sends a request to Jira and returns the answer. Used by everything that reads or writes tickets.
function Invoke-Jira([string] $Method, [string] $Path, $Body) {
    $credentials = [Text.Encoding]::UTF8.GetBytes("$($env:JIRA_USER):$($env:JIRA_TOKEN)")
    $request = @{
        Uri         = "$jiraBaseUrl$Path"
        Method      = $Method
        Headers     = @{ Authorization = "Basic $([Convert]::ToBase64String($credentials))" }
        ContentType = 'application/json'
    }
    if ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 100 -Compress
        $request.Body = [Text.Encoding]::UTF8.GetBytes($json)
    }
    Invoke-RestMethod @request @timeouts
}

# ---------- Step 4: add the new alerts to a ticket that is not started ----------

# Returns the newest ticket that is not started and still fits into one wave with all the new alerts, or nothing.
function Find-TicketWithRoom($Tickets, $Alerts, $NewAlerts) {
    foreach ($ticket in $Tickets | Where-Object NotStarted) {
        $ticketAlerts = Get-TicketAlert $ticket $Alerts $NewAlerts
        $repositoryCount = @($ticketAlerts.Repository | Sort-Object -Unique).Count
        if ($repositoryCount -le $maxRepositoriesPerWave) {
            return $ticket
        }
    }
}

# Returns the alerts a ticket has to list after the update: its own that are still open, and the new ones.
function Get-TicketAlert($Ticket, $Alerts, $NewAlerts) {
    $Alerts | Where-Object { $_.Id -in $Ticket.AlertIds -or $_.Id -in $NewAlerts.Id }
}

# Adds the new alerts to a ticket: rewrites it, or comments on it when somebody else edited its description.
# $TicketAlerts: all the alerts the ticket has to list, $NewAlerts included.
function Update-JiraTicket($Ticket, $TicketAlerts, $NewAlerts) {
    $key = $Ticket.Key
    $editedFields = @(Get-EditedField $key)
    $descriptionEdited = $editedFields -contains 'description'

    if ($DryRun) {
        if ($descriptionEdited) {
            Write-DryRun "comment on $key, whose description was edited" $NewAlerts $Ticket.Wave
        }
        else {
            Write-DryRun "rewrite $key" $TicketAlerts $Ticket.Wave
        }
        return
    }

    $script:phase = 'updating the Jira ticket'
    $state = Get-TicketState $TicketAlerts $Ticket.Wave
    if ($descriptionEdited) {
        $comment = New-Document @(
            New-Paragraph (New-Text 'New alerts. The description was edited, so they are not added there.')
            New-AlertTable $NewAlerts
        )
        Invoke-Jira Post "/rest/api/3/issue/$key/comment" @{ body = $comment } | Out-Null
        # In this order a failure repeats the comment in the next run; in the other one it would lose the alerts.
        $script:phase = 'saving the list of alerts after commenting on the Jira ticket'
        Invoke-Jira Put "/rest/api/3/issue/$key/properties/$label" $state | Out-Null
    }
    else {
        $fields = Get-TicketFields $TicketAlerts $Ticket.Wave
        if ($editedFields -contains 'summary') {
            $fields.Remove('summary')
        }
        $change = @{
            fields     = $fields
            properties = @(@{ key = $label; value = $state })
        }
        Invoke-Jira Put "/rest/api/3/issue/$key" $change | Out-Null
    }
    Write-Host "Added $($NewAlerts.Count) alerts to $key."
}

# Returns the fields of a ticket that another account changed. Called before a rewrite, so that no edit is lost.
function Get-EditedField([string] $Key) {
    $startAt = 0
    do {
        $page = Invoke-Jira Get "/rest/api/3/issue/$Key/changelog?startAt=$startAt&maxResults=100"
        # A change without an author is Jira's own.
        $edits = $page.values | Where-Object { $_.author.accountId -and $_.author.accountId -ne $ownAccountId }
        $edits.items.fieldId
        $startAt += @($page.values).Count
    } while (@($page.values).Count -and -not $page.isLast)
}

# ---------- Step 5: create the tickets ----------

# Creates one ticket per wave of repositories, the ones with active keys in the first wave.
function New-TicketPerWave($Alerts) {
    $rows = @(Get-RepositoryRow $Alerts)
    $waveCount = [int] [Math]::Ceiling($rows.Count / $maxRepositoriesPerWave)

    foreach ($number in 1..$waveCount) {
        $skip = ($number - 1) * $maxRepositoriesPerWave
        $waveRows = $rows | Select-Object -Skip $skip -First $maxRepositoriesPerWave
        $waveAlerts = @($waveRows | ForEach-Object { $_.Active + $_.Unchecked })
        # A single ticket needs no number.
        $wave = if ($waveCount -gt 1) {
            "$number of $waveCount"
        }
        New-JiraTicket $waveAlerts $wave
    }
}

# Creates one ticket for the reviewer, in the current sprint.
function New-JiraTicket($Alerts, [string] $Wave) {
    $script:phase = 'looking up the active sprint'
    $sprintId = if ($env:JIRA_TOKEN) {
        Get-ActiveSprintId
    }

    if ($DryRun) {
        Write-DryRun 'create a ticket' $Alerts $Wave
        return
    }

    $fields = Get-TicketFields $Alerts $Wave
    $fields.project = @{ key = $jiraProject }
    $fields.issuetype = @{ name = 'Task' }
    $fields.priority = @{ name = 'High' }
    $fields.assignee = @{ accountId = $assigneeAccountId }
    $fields.labels = @($label)
    if ($sprintId) {
        $fields.$sprintField = $sprintId
    }

    $script:phase = 'creating the Jira ticket'
    $state = Get-TicketState $Alerts $Wave
    $issue = @{
        fields     = $fields
        properties = @(@{ key = $label; value = $state })
    }
    $created = Invoke-Jira Post '/rest/api/3/issue' $issue
    Write-Host "Created $jiraBaseUrl/browse/$($created.key) with $($Alerts.Count) alerts."
}

# Returns the id of the current sprint. Nothing between two sprints: the ticket is then created without one.
function Get-ActiveSprintId {
    $sprints = (Invoke-Jira Get "/rest/agile/1.0/board/$sprintBoardId/sprint?state=active").values
    # The board can also show sprints of other boards.
    $ownSprint = $sprints | Where-Object originBoardId -EQ $sprintBoardId | Select-Object -First 1
    $ownSprint.id
}

# ---------- What a ticket says (steps 4 and 5) ----------

# Returns the title and the description of a ticket. Used to create and to rewrite one.
# $Wave: "1 of 2" when one run needs several tickets, otherwise empty.
function Get-TicketFields($Alerts, [string] $Wave) {
    $repositoryCount = @($Alerts.Repository | Sort-Object -Unique).Count
    $title = "[Secret alerts] $($Alerts.Count) in $repositoryCount public repo(s), $(Get-Date -Format 'yyyy-MM-dd')"
    if ($Wave) {
        $title += ", wave $Wave"
    }

    $task = 'Rotate every key below, then close its alert in GitHub. These keys still work, or GitHub could not ' +
    'check them. Private keys, connection strings and passwords are in the Generic list of the alerts page.'
    $rules = 'New alerts are added here until the ticket is In progress, and go to a new ticket after that. An alert ' +
    'still open when this ticket is closed goes to the next ticket.'

    @{
        summary     = $title
        description = New-Document @(
            New-Paragraph (New-Text '*** Automatic ticket from GitHub secret scanning ***')
            New-Paragraph (New-Text $task)
            New-AlertTable $Alerts
            New-Paragraph (New-Text $rules)
        )
    }
}

# Returns what the next runs need to know about a ticket, kept in its issue property and read by ConvertTo-Ticket.
# The wave is there for the title of a rewritten ticket.
function Get-TicketState($Alerts, [string] $Wave) {
    @{ alerts = @($Alerts.Id); wave = $Wave }
}

# Returns the alerts by repository, the ones with the most active keys first. Used for the table, the waves and the
# dry run, so all three have the same order.
function Get-RepositoryRow($Alerts) {
    $rows = $Alerts | Group-Object Repository | ForEach-Object {
        [pscustomobject]@{
            Repository = $_.Name
            Active     = @($_.Group | Where-Object Active)
            Unchecked  = @($_.Group | Where-Object { -not $_.Active })
        }
    }
    $mostActive = @{ Expression = { $_.Active.Count }; Descending = $true }
    $mostUnchecked = @{ Expression = { $_.Unchecked.Count }; Descending = $true }
    $rows | Sort-Object $mostActive, $mostUnchecked, Repository
}

# Returns the table of a ticket or a comment, one row per repository.
function New-AlertTable($Alerts) {
    $titles = 'Repository', 'Active', 'Could not be checked', 'Status'
    $headerCells = $titles | ForEach-Object { New-Cell 'tableHeader' (New-Text $_) }
    $tableRows = @(New-Row $headerCells)

    foreach ($row in Get-RepositoryRow $Alerts) {
        $repositoryUrl = "https://github.com/$organization/$($row.Repository)"
        $tableRows += New-Row @(
            New-Cell 'tableCell' (New-Text $row.Repository $repositoryUrl)
            New-Cell 'tableCell' (New-CountText $row.Active $repositoryUrl 'active')
            New-Cell 'tableCell' (New-CountText $row.Unchecked $repositoryUrl 'unknown')
            New-Cell 'tableCell' (New-Text 'To do')
        )
    }
    @{ type = 'table'; content = $tableRows }
}

# Returns the text of a count cell, e.g. "2 (#3, #4)". The count links to the alerts. Their numbers are there because
# the linked list also shows alerts of other tickets.
function New-CountText($Alerts, [string] $RepositoryUrl, [string] $Validity) {
    if ($Alerts.Count -eq 0) {
        return New-Text '0'
    }

    $url = "$RepositoryUrl/security/secret-scanning?query=is%3Aopen+validity%3A$Validity"
    if ($Alerts.Count -eq 1) {
        $url = $Alerts[0].Url
    }

    # The first 20, so that one repository cannot fill the description.
    $firstNumbers = $Alerts.Number | Sort-Object | Select-Object -First 20
    $numbers = ($firstNumbers | ForEach-Object { "#$_" }) -join ', '
    if ($Alerts.Count -gt 20) {
        $numbers += ', ...'
    }

    New-Text "$($Alerts.Count)" $url
    New-Text " ($numbers)"
}

# The building blocks of a Jira text, in the Atlassian Document Format:
# https://developer.atlassian.com/cloud/jira/platform/apis/document/structure/
function New-Document($Content) {
    @{ type = 'doc'; version = 1; content = @($Content) }
}
function New-Paragraph($Texts) {
    @{ type = 'paragraph'; content = @($Texts) }
}
function New-Text([string] $Text, [string] $Url) {
    $node = @{ type = 'text'; text = $Text }
    if ($Url) {
        $link = @{ type = 'link'; attrs = @{ href = $Url } }
        $node.marks = @($link)
    }
    $node
}
function New-Row($Cells) {
    @{ type = 'tableRow'; content = @($Cells) }
}
# $Type: tableHeader or tableCell.
function New-Cell([string] $Type, $Texts) {
    @{ type = $Type; content = @(New-Paragraph $Texts) }
}

# ---------- Messages ----------

# Prints what a run would do. Called instead of every write to Jira in a dry run.
function Write-DryRun([string] $Action, $Alerts, [string] $Wave) {
    Write-Host "Dry run: would $Action"
    Write-Host "Task, priority High: $((Get-TicketFields $Alerts $Wave).summary)"
    $rows = Get-RepositoryRow $Alerts | ForEach-Object {
        [pscustomobject]@{
            Repository             = $_.Repository
            Active                 = $_.Active.Count
            'Could not be checked' = $_.Unchecked.Count
        }
    }
    $rows | Format-Table | Out-String | Write-Host
}

# Leaves the weekly Teams message for Send-SecretAlertTicketsMessage.ps1. Called on Mondays, after the tickets.
function Write-WeeklyMessage {
    $script:phase = 'counting the covered repositories'
    $coverage = Get-Coverage
    "Secret alert tickets: the job is running, $coverage public repositories covered" | Set-Content $MessagePath
}

# Leaves the Teams message about a failure: the phase and the HTTP status, never the error text, which can have details.
function Write-FailureMessage($ErrorRecord) {
    $message = "Secret alert tickets failed while $phase"
    $status = $ErrorRecord.Exception.Response.StatusCode
    if ($status) {
        $message += " (HTTP $([int] $status))"
    }
    $message | Set-Content $MessagePath
}

# Returns "<covered> of <all>": the public repositories whose alerts can be read, of all that are not archived.
# Called for the weekly message.
function Get-Coverage {
    $allRepositories = Invoke-GitHub "/orgs/$organization/repos?type=public&per_page=100"
    $repositories = @($allRepositories | Where-Object { -not $_.archived })
    $covered = @($repositories | Where-Object { Test-Covered $_.name }).Count

    # The daily runs would find no alerts and look fine.
    if (-not $covered) {
        throw 'No public repository is covered: check the installation of the GitHub App.'
    }
    "$covered of $($repositories.Count)"
}

# Whether the alerts of a repository can be read.
function Test-Covered([string] $Repository) {
    $path = "/repos/$organization/$Repository/secret-scanning/alerts?state=open&hide_secret=true&per_page=100"
    try {
        Invoke-GitHub $path | Out-Null
        return $true
    }
    catch {
        $status = [int] $_.Exception.Response.StatusCode
        $scanningOff = $status -eq 404
        $appNotInstalled = $status -eq 403 -and "$($_.ErrorDetails)" -match 'not accessible'
        # Anything else, such as a rate limit, fails the run: the number would be wrong.
        if (-not $scanningOff -and -not $appNotInstalled) {
            throw
        }
        return $false
    }
}

# ---------- Start ----------

Invoke-Run
