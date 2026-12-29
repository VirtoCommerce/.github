#requires -Version 7.4
<#
.SYNOPSIS
    Sends the Teams message about a failed run of the secret alert tickets.

.DESCRIPTION
    Called by the last step of secret-alert-tickets.yml when a step before it failed.

    Calls post-teams-notification.ps1, not the action publish-teams-webhook-notification: the action prints what it
    sends in the log.

    TEAMS_WEBHOOK_URL, TEAMS_MENTIONS and the GITHUB_ variables of the run come from the environment.

    Prints only fixed texts, because the logs of this repository are public.
#>
[CmdletBinding()]
param(
    # The file with what failed, the same as for Publish-SecretAlertTickets.ps1. It may be missing.
    [Parameter(Mandatory)]
    [string] $MessagePath
)

$ErrorActionPreference = 'Stop'

if (-not $env:TEAMS_WEBHOOK_URL) {
    '::warning::TEAMS_WEBHOOK_URL is not set, no Teams notification sent.'
    exit 0
}

# Step 1. Find out what failed. Without the file, a step before the script failed, or the script ran out of time.
$failure = 'failed before the script started, or ran out of time'
if (Test-Path $MessagePath) {
    $failure = (Get-Content -Raw $MessagePath).Trim()
}

# Step 2. Send it.
try {
    $message = @{
        teamsWebhookUrl = $env:TEAMS_WEBHOOK_URL
        # A PowerShell hashtable[] literal, evaluated as in the action.
        mentions        = Invoke-Expression $env:TEAMS_MENTIONS
        title           = 'Secret alert tickets failed'
        # What failed goes here and not in the title, which does not wrap.
        workflowName    = "$env:GITHUB_WORKFLOW $failure"
        buildId         = $env:GITHUB_RUN_ID
        githubRepo      = $env:GITHUB_REPOSITORY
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
