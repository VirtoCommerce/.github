#requires -Version 7.4
<#
.SYNOPSIS
    Sends the Teams message of a secret alert tickets run, if it has one.

.DESCRIPTION
    Publish-SecretAlertTickets.ps1 leaves the title of a message once a week and when it fails. A failure without one: a
    step before it failed, or it ran out of time. A failure is an alarm that mentions people, the weekly message is not.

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

$title = if (Test-Path $MessagePath) { (Get-Content -Raw $MessagePath).Trim() }
elseif ($Failed) { 'Secret alert tickets failed before the script started, or it ran out of time' }
if (-not $title) {
    'Nothing to send.'
    exit 0
}
if (-not $env:TEAMS_WEBHOOK_URL) {
    '::warning::TEAMS_WEBHOOK_URL is not set, no Teams notification sent.'
    exit 0
}

# TEAMS_MENTIONS is a PowerShell hashtable[] literal. Everyone with write access can change the variable, so it is read as
# data here, not run: the job has the secrets of the environment. Unreadable - no mentions.
$mentions = @()
if ($Failed) {
    try {
        $literal = [System.Management.Automation.Language.Parser]::ParseInput("$env:TEAMS_MENTIONS", [ref] $null, [ref] $null)
        $tables = $literal.FindAll({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $true)
        $mentions = @($tables | ForEach-Object { $_.SafeGetValue() } | Where-Object { $_.id -and $_.name })
    }
    catch { $mentions = @() }
    if (-not $mentions) { 'Nobody mentioned: TEAMS_MENTIONS has no readable entry.' }
}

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
    # The script sets it only when it fails.
    $global:LASTEXITCODE = 0
    & "$PSScriptRoot/../actions/publish-teams-webhook-notification/scripts/post-teams-notification.ps1" @message *> $null
    if ($LASTEXITCODE) { throw 'Not sent.' }
}
catch {
    'Failed.'
    exit 1
}
'Finished.'
