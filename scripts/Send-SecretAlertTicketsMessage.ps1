#requires -Version 7.4
<#
.SYNOPSIS
    Sends the Teams message of a secret alert tickets run, if it has one.

.DESCRIPTION
    Called by the last step of secret-alert-tickets.yml, after every run. Publish-SecretAlertTickets.ps1 leaves the
    title of a message once a week and when it fails. A failure without one: a step before it failed, or it ran out of
    time. A failure is an alarm that mentions people, the weekly message is not.

    Calls post-teams-notification.ps1, not the action publish-teams-webhook-notification: the action runs TEAMS_MENTIONS
    as code, and prints the title in the log.

    TEAMS_WEBHOOK_URL, TEAMS_MENTIONS and the GITHUB_ variables of the run come from the environment.

    Prints only fixed texts, because the logs of this repository are public.
#>
[CmdletBinding()]
param(
    # The file for the title, the same as for Publish-SecretAlertTickets.ps1. It may be missing.
    [Parameter(Mandatory)]
    [string] $MessagePath,

    # Whether the run failed.
    [switch] $Failed
)

$ErrorActionPreference = 'Stop'

# Step 1. Find out what to say. Nothing after an ordinary successful run.
$title = if (Test-Path $MessagePath) {
    (Get-Content -Raw $MessagePath).Trim()
}
elseif ($Failed) {
    'Secret alert tickets failed before the script started, or it ran out of time'
}
if (-not $title) {
    'Nothing to send.'
    exit 0
}
if (-not $env:TEAMS_WEBHOOK_URL) {
    '::warning::TEAMS_WEBHOOK_URL is not set, no Teams notification sent.'
    exit 0
}

# Step 2. Find out whom to mention: only for a failure.
# TEAMS_MENTIONS is a PowerShell hashtable[] literal, e.g. '@(@{id = "..."; name = "..."})'. Everyone with write access
# can change the variable, so it is read as data here, not run: the job has the secrets of the environment.
# Unreadable - no mentions.
$mentions = @()
if ($Failed) {
    try {
        $parser = [System.Management.Automation.Language.Parser]
        $literal = $parser::ParseInput("$env:TEAMS_MENTIONS", [ref] $null, [ref] $null)
        $isTable = { param($node) $node -is [System.Management.Automation.Language.HashtableAst] }
        $tables = $literal.FindAll($isTable, $true)
        # SafeGetValue reads constants and refuses anything that would have to run.
        $mentions = @($tables | ForEach-Object { $_.SafeGetValue() } | Where-Object { $_.id -and $_.name })
    }
    catch {
        $mentions = @()
    }
    if (-not $mentions) {
        'Nobody mentioned: TEAMS_MENTIONS has no readable entry.'
    }
}

# Step 3. Send it.
try {
    $message = @{
        teamsWebhookUrl = $env:TEAMS_WEBHOOK_URL
        mentions        = $mentions
        title           = $title
        workflowName    = $env:GITHUB_WORKFLOW
        buildId         = $env:GITHUB_RUN_ID
        githubRepo      = $env:GITHUB_REPOSITORY
        neutral         = -not $Failed
    }
    # The script called here sets it only when it fails, and prints error texts, which must not reach the public log.
    $global:LASTEXITCODE = 0
    $teamsScripts = "$PSScriptRoot/../actions/publish-teams-webhook-notification/scripts"
    & "$teamsScripts/post-teams-notification.ps1" @message *> $null
    if ($LASTEXITCODE) {
        throw 'Not sent.'
    }
}
catch {
    'Failed.'
    exit 1
}
'Finished.'
