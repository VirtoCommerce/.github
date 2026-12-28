# Functions for the scripts that report in Jira. Loaded with: . "$PSScriptRoot/Jira.ps1"
# Used by Publish-ImageScanReport.ps1 and Publish-SecretAlertTickets.ps1.
#
# The requests need two variables of the script that loads this file:
#   $JiraBaseUrl: the address of the Jira API: the site, or api.atlassian.com for a token with scopes;
#   $headers: the Authorization and Content-Type headers.

# ---------- Text of a ticket or a comment ----------

# The building blocks of a Jira text, in the Atlassian Document Format:
# https://developer.atlassian.com/cloud/jira/platform/apis/document/structure/
function New-Text($text, $marks) {
    $node = @{ type = 'text'; text = "$text" }
    if ($marks) {
        $node.marks = @($marks)
    }
    $node
}
function New-Link($text, $href) {
    New-Text $text @{ type = 'link'; attrs = @{ href = "$href" } }
}
# Takes any number of texts and links.
function New-Paragraph {
    @{ type = 'paragraph'; content = @($args | ForEach-Object { $_ }) }
}
function New-BulletList($items) {
    @{
        type    = 'bulletList'
        content = @($items | ForEach-Object { @{ type = 'listItem'; content = @($_) } })
    }
}

# ---------- Requests ----------

# Sends a request to Jira and returns the answer.
function Invoke-Jira([string] $Method, [string] $Path, $Body) {
    if ($null -eq $Body) {
        return Invoke-RestMethod -Uri "$JiraBaseUrl$Path" -Headers $headers -Method $Method
    }
    $json = $Body | ConvertTo-Json -Depth 100 -Compress
    Invoke-RestMethod -Uri "$JiraBaseUrl$Path" -Headers $headers -Method $Method -Body ([Text.Encoding]::UTF8.GetBytes($json))
}

# Adds a comment to a ticket. $Content: paragraphs, lists or tables.
function Add-JiraComment([string] $Key, $Content) {
    $comment = @{ type = 'doc'; version = 1; content = @($Content) }
    Invoke-Jira Post "/rest/api/3/issue/$Key/comment" @{ body = $comment } | Out-Null
}

# Which of the ticket's description and summary any account but this script's (a person, an automation rule)
# changed; the changelog does not include the creation. Those fields are not rewritten, so nothing written there is lost.
function Get-EditedFields([string] $Key) {
    $me = (Invoke-Jira Get '/rest/api/3/myself').accountId
    $edited = [System.Collections.Generic.HashSet[string]]::new()
    $startAt = 0
    do {
        $page = Invoke-Jira Get "/rest/api/3/issue/$Key/changelog?startAt=$startAt&maxResults=100"
        $values = @($page.values)
        # A change without an author is Jira's own, not an edit.
        foreach ($change in @($values | Where-Object { $_.author.accountId -and $_.author.accountId -ne $me })) {
            foreach ($item in @($change.items)) {
                $field = if ($item.fieldId) {
                    "$($item.fieldId)"
                }
                else {
                    "$($item.field)"
                }
                if (@('description', 'summary') -contains $field) {
                    [void] $edited.Add($field)
                }
            }
        }
        $startAt += $values.Count
    } while ($values.Count -and -not $page.isLast)
    return , @($edited)
}
