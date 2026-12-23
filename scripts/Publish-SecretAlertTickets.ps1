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
      - otherwise, or when that ticket has no room for all of them: a new ticket. Alerts of a closed ticket that are still open are new
        again, so they come back here.
    Closing an alert, or a key turning from not checked to active, does not change a ticket by itself.

    A ticket is found by its label, and the alerts it lists are kept in the issue property named after the label,
    not read back from the description, which people may edit.

    GH_TOKEN, JIRA_USER and JIRA_TOKEN come from the environment.

    The output has ticket keys, counts and raw errors, and in a dry run repository names: the workflow discards it,
    because the logs of this repository are public.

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

if ($Weekly -and -not $MessagePath) { throw '-Weekly needs -MessagePath.' }
if ($DryRun -and $env:GITHUB_ACTIONS) { throw 'A dry run prints alert details, and the logs here are public: run it locally.' }

function Invoke-GitHub([string] $Path) {
    $headers = @{ Authorization = "Bearer $env:GH_TOKEN"; Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
    # Follows the pages; each one comes as an array, unrolled here.
    Invoke-RestMethod -Uri "https://api.github.com$Path" -Headers $headers -FollowRelLink @timeouts | ForEach-Object { $_ }
}

function Invoke-Jira([string] $Method, [string] $Path, $Body) {
    $auth = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($env:JIRA_USER):$($env:JIRA_TOKEN)"))
    $request = @{ Uri = "$jiraBaseUrl$Path"; Method = $Method; Headers = @{ Authorization = "Basic $auth" }; ContentType = 'application/json' }
    if ($null -ne $Body) { $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 100 -Compress)) }
    Invoke-RestMethod @request @timeouts
}

# --- GitHub ---
function Get-ReportableAlert {
    $path = "/orgs/$organization/secret-scanning/alerts?state=open&hide_secret=true&per_page=100"
    foreach ($alert in @(Invoke-GitHub $path) + @(Invoke-GitHub "$path&secret_type=$($genericSecretTypes -join ',')")) {
        # Anything but "inactive" is reported, so a validity GitHub leaves out counts as not checked.
        if ($alert.repository.private -ne $false -or $alert.validity -eq 'inactive') { continue }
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

# "<covered> of <all>": the public repositories whose alerts can be read, of all that are not archived.
function Get-Coverage {
    $repositories = @(Invoke-GitHub "/orgs/$organization/repos?type=public&per_page=100" | Where-Object { -not $_.archived })
    $covered = 0
    foreach ($repository in $repositories) {
        try {
            Invoke-GitHub "/repos/$organization/$($repository.name)/secret-scanning/alerts?state=open&hide_secret=true&per_page=100" | Out-Null
            $covered++
        }
        catch {
            # Not covered: secret scanning is off (404), or the GitHub App is not installed there (403, "not
            # accessible"). Anything else, such as a rate limit, fails the run: the number would be wrong.
            $status = [int] $_.Exception.Response.StatusCode
            if ($status -ne 404 -and -not ($status -eq 403 -and "$($_.ErrorDetails)" -match 'not accessible')) { throw }
        }
    }
    # The daily runs would find no alerts and look fine.
    if (-not $covered) { throw 'No public repository is covered: check the installation of the GitHub App.' }
    "$covered of $($repositories.Count)"
}

# --- Ticket content (Atlassian Document Format) ---
function New-Text([string] $Text, [string] $Url) {
    $node = @{ type = 'text'; text = $Text }
    if ($Url) { $node.marks = @(@{ type = 'link'; attrs = @{ href = $Url } }) }
    $node
}
function New-Paragraph($Nodes) { @{ type = 'paragraph'; content = @($Nodes) } }
function New-Row([string] $CellType, $Cells) {
    @{ type = 'tableRow'; content = @($Cells | ForEach-Object { @{ type = $CellType; content = @(New-Paragraph $_.Nodes) } }) }
}

# The count linked to the alerts, and their numbers: the linked list also shows alerts of other tickets.
function Get-CountCell($Alerts, [string] $Repository, [string] $Validity) {
    if ($Alerts.Count -eq 0) { return @{ Nodes = New-Text '0' } }
    $url = if ($Alerts.Count -eq 1) { $Alerts[0].Url }
    else { "https://github.com/$organization/$Repository/security/secret-scanning?query=is%3Aopen+validity%3A$Validity" }
    # The first 20, so that one repository cannot fill the description.
    $numbers = ($Alerts.Number | Sort-Object | Select-Object -First 20 | ForEach-Object { "#$_" }) -join ', '
    if ($Alerts.Count -gt 20) { $numbers += ', ...' }
    @{ Nodes = @((New-Text "$($Alerts.Count)" $url), (New-Text " ($numbers)")) }
}

# One row per repository, the ones with active keys first.
function Get-RepositoryRow($Alerts) {
    $Alerts | Group-Object Repository | ForEach-Object {
        [pscustomobject]@{
            Repository = $_.Name
            Active     = @($_.Group | Where-Object Active)
            Unchecked  = @($_.Group | Where-Object { -not $_.Active })
        }
    } | Sort-Object @{ Expression = { $_.Active.Count }; Descending = $true }, @{ Expression = { $_.Unchecked.Count }; Descending = $true }, Repository
}

function New-AlertTable($Alerts) {
    $rows = @(New-Row 'tableHeader' @('Repository', 'Active', 'Could not be checked', 'Status' | ForEach-Object { @{ Nodes = New-Text $_ } }))
    foreach ($row in Get-RepositoryRow $Alerts) {
        $rows += New-Row 'tableCell' @(
            @{ Nodes = New-Text $row.Repository "https://github.com/$organization/$($row.Repository)" }
            Get-CountCell $row.Active $row.Repository 'active'
            Get-CountCell $row.Unchecked $row.Repository 'unknown'
            @{ Nodes = New-Text 'To do' }
        )
    }
    @{ type = 'table'; content = $rows }
}

function New-Document($Content) { @{ type = 'doc'; version = 1; content = @($Content) } }

# $Wave: "1 of 2" when one run needs several tickets, otherwise empty.
function Get-TicketFields($Alerts, [string] $Wave) {
    $repositoryCount = @($Alerts.Repository | Sort-Object -Unique).Count
    @{
        summary     = "[Secret alerts] $($Alerts.Count) in $repositoryCount public repo(s), $(Get-Date -Format 'yyyy-MM-dd')$(if ($Wave) { ", wave $Wave" })"
        description = New-Document @(
            New-Paragraph (New-Text '*** Automatic ticket from GitHub secret scanning ***')
            New-Paragraph (New-Text 'Rotate every key below, then close its alert in GitHub. These keys still work, or GitHub could not check them. Private keys, connection strings and passwords are in the Generic list of the alerts page.')
            New-AlertTable $Alerts
            New-Paragraph (New-Text 'New alerts are added here until the ticket is In progress, and go to a new ticket after that. An alert still open when this ticket is closed goes to the next ticket.')
        )
    }
}
# The value of the issue property. The wave is kept for the title of a rewritten ticket.
function Get-TicketState($Alerts, [string] $Wave) { @{ alerts = @($Alerts.Id); wave = $Wave } }

# --- Jira ---
function Get-OpenTicket {
    $query = @{
        jql        = "project = $jiraProject AND labels = `"$label`" AND statusCategory != Done ORDER BY created DESC"
        fields     = @('status')
        properties = @($label)
        maxResults = 100
    }
    do {
        $page = Invoke-Jira Post '/rest/api/3/search/jql' $query
        foreach ($issue in $page.issues) {
            $alertIds = @($issue.properties.$label.alerts | Where-Object { $_ })
            # Its alerts would be reported a second time. A cloned ticket has the label but not the property.
            if (-not $alertIds) {
                $script:phase = "checking the open Jira tickets: one has the label $label but no list of alerts, remove the label or close it"
                throw "$($issue.key) has the label $label but no list of alerts: remove the label or close it."
            }
            [pscustomobject]@{ Key = $issue.key; NotStarted = $issue.fields.status.statusCategory.key -eq 'new'; AlertIds = $alertIds; Wave = "$($issue.properties.$label.wave)" }
        }
        $query.nextPageToken = $page.nextPageToken
    } while ($page.nextPageToken)
}

# The fields of a ticket that another account changed. A change without an author is Jira's own.
function Get-EditedField([string] $Key) {
    $startAt = 0
    do {
        $page = Invoke-Jira Get "/rest/api/3/issue/$Key/changelog?startAt=$startAt&maxResults=100"
        ($page.values | Where-Object { $_.author.accountId -and $_.author.accountId -ne $ownAccountId }).items.fieldId
        $startAt += @($page.values).Count
    } while (@($page.values).Count -and -not $page.isLast)
}

function Get-ActiveSprintId {
    # The board can also show sprints of other boards.
    $sprints = (Invoke-Jira Get "/rest/agile/1.0/board/$sprintBoardId/sprint?state=active").values
    ($sprints | Where-Object originBoardId -EQ $sprintBoardId | Select-Object -First 1).id
}

function Write-DryRun([string] $Action, $Alerts, [string] $Wave) {
    Write-Host "Dry run: would $Action"
    Write-Host "Task, priority High: $((Get-TicketFields $Alerts $Wave).summary)"
    Get-RepositoryRow $Alerts | ForEach-Object {
        [pscustomobject]@{
            Repository             = $_.Repository
            Active                 = $_.Active.Count
            'Could not be checked' = $_.Unchecked.Count
        }
    } | Format-Table | Out-String | Write-Host
}

# $TicketAlerts: all the alerts the ticket has to list, $NewAlerts included.
function Update-JiraTicket($Ticket, $TicketAlerts, $NewAlerts) {
    $key = $Ticket.Key
    $editedFields = @(Get-EditedField $key)
    $descriptionEdited = $editedFields -contains 'description'
    if ($DryRun) {
        if ($descriptionEdited) { Write-DryRun "comment on $key, whose description was edited" $NewAlerts $Ticket.Wave }
        else { Write-DryRun "rewrite $key" $TicketAlerts $Ticket.Wave }
        return
    }

    $script:phase = 'updating the Jira ticket'
    if ($descriptionEdited) {
        $comment = New-Document @((New-Paragraph (New-Text 'New alerts. The description was edited, so they are not added there.')), (New-AlertTable $NewAlerts))
        Invoke-Jira Post "/rest/api/3/issue/$key/comment" @{ body = $comment } | Out-Null
        # In this order a failure repeats the comment in the next run; in the other one it would lose the alerts.
        $script:phase = 'saving the list of alerts after commenting on the Jira ticket'
        Invoke-Jira Put "/rest/api/3/issue/$key/properties/$label" (Get-TicketState $TicketAlerts $Ticket.Wave) | Out-Null
    }
    else {
        $fields = Get-TicketFields $TicketAlerts $Ticket.Wave
        if ($editedFields -contains 'summary') { $fields.Remove('summary') }
        Invoke-Jira Put "/rest/api/3/issue/$key" @{ fields = $fields; properties = @(@{ key = $label; value = Get-TicketState $TicketAlerts $Ticket.Wave }) } | Out-Null
    }
    Write-Host "Added $($NewAlerts.Count) alerts to $key."
}

function New-JiraTicket($Alerts, [string] $Wave) {
    $script:phase = 'looking up the active sprint'
    # None between two sprints: the ticket is then created without one.
    $sprintId = if ($env:JIRA_TOKEN) { Get-ActiveSprintId }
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
    if ($sprintId) { $fields.$sprintField = $sprintId }

    $script:phase = 'creating the Jira ticket'
    $created = Invoke-Jira Post '/rest/api/3/issue' @{ fields = $fields; properties = @(@{ key = $label; value = Get-TicketState $Alerts $Wave }) }
    Write-Host "Created $jiraBaseUrl/browse/$($created.key) with $($Alerts.Count) alerts."
}

function Publish-Ticket {
    $script:phase = 'reading GitHub alerts'
    $alerts = @(Get-ReportableAlert)

    $tickets = @(if (-not $DryRun -or $env:JIRA_TOKEN) {
            # First, because with an expired token the search finds no tickets instead of failing.
            $script:phase = 'signing in to Jira'
            $script:ownAccountId = (Invoke-Jira Get '/rest/api/3/myself').accountId
            $script:phase = 'reading Jira tickets'
            Get-OpenTicket
        })
    $newAlerts = @($alerts | Where-Object Id -NotIn $tickets.AlertIds)
    if (-not $newAlerts) {
        Write-Host "No new alerts: $($alerts.Count) to report, all in open tickets."
        return
    }

    foreach ($ticket in $tickets | Where-Object NotStarted) {
        $ticketAlerts = @($alerts | Where-Object { $_.Id -in $ticket.AlertIds -or $_.Id -in $newAlerts.Id })
        if (@($ticketAlerts.Repository | Sort-Object -Unique).Count -le $maxRepositoriesPerWave) {
            Update-JiraTicket $ticket $ticketAlerts $newAlerts
            return
        }
    }

    $rows = @(Get-RepositoryRow $newAlerts)
    $waveCount = [int] [Math]::Ceiling($rows.Count / $maxRepositoriesPerWave)
    foreach ($number in 1..$waveCount) {
        $waveRows = $rows | Select-Object -Skip (($number - 1) * $maxRepositoriesPerWave) -First $maxRepositoriesPerWave
        $wave = if ($waveCount -gt 1) { "$number of $waveCount" }
        New-JiraTicket @($waveRows | ForEach-Object { $_.Active + $_.Unchecked }) $wave
    }
}

$phase = 'starting'
try {
    Publish-Ticket
    if ($Weekly) {
        $phase = 'counting the covered repositories'
        "Secret alert tickets: the job is running, $(Get-Coverage) public repositories covered" | Set-Content $MessagePath
    }
}
catch {
    if ($MessagePath) {
        $status = $_.Exception.Response.StatusCode
        "Secret alert tickets failed while $phase$(if ($status) { " (HTTP $([int] $status))" })" | Set-Content $MessagePath
    }
    throw
}
