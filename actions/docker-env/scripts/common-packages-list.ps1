<#
.SYNOPSIS
    Composes package.json for custom module installation.
.DESCRIPTION
    Downloads and processes custom modules, resolves dependencies, and generates an updated package.json file.
    The resolution summary shows a Source column for each module and for the platform version:
      PR:required  - pinned via requiredModulesListUrl
      edge         - latest version from the edge packages list
      script:fixed - hardcoded as always required by this script
      custom       - the custom module under test
      dep:<Id>     - added or upgraded by the named module's dependency declaration
.PARAMETER customModuleId
    The ID of the custom module to process.
.PARAMETER customModuleUrl
    The URL where the custom module can be downloaded from.
    The module is then installed from the public prerelease blob or a GitHub release,
    by the name and version its manifest gives.
.PARAMETER customModulePath
    Instead of customModuleUrl: the path of a module zip on this machine.
    vc-build installs that very file (a "Local" source in new-packages.json), so the
    module needs no copy on a public feed. Give one of customModuleUrl and customModulePath.
.PARAMETER requiredModulesListUrl
    The URL where the required modules list can be downloaded from.
    The file must be a JSON array of objects with 'Id' and 'Version' fields.
    'VirtoCommerce.Platform' is a special Id that sets the platform version.
    Example: [{"Id":"VirtoCommerce.Platform","Version":"3.x.x"},{"Id":"VirtoCommerce.SomeModule","Version":"3.x.x"}]
#>
[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$customModuleId,
    [string]$customModuleUrl = '',
    [string]$customModulePath = '',
    [string]$requiredModulesListUrl = '',
    # Resolve versions and write ./new-packages.json, but skip vc-build install and cleanup —
    # lets a caller cache ./publish keyed on the resolved manifest and skip on cache hit.
    [switch]$SkipInstall
)

function IsAlfa {
    param (
        $version
    )
    if ($version -match '[A-za-z-]') {
        return $true
    }
    else {
        return $false
    }
}

function CompareVersions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$currentVersion,
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$requiredVersion,
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$moduleId,
        [string]$patchVersionRegex = '(?<patchVersion>\b\d+)[-a-zA-Z]+'
    )
    $currentVerSplitted = $currentVersion.split('.')
    $requiredVerSplitted = $requiredVersion.split('.')
    Write-Verbose "Comparing versions for $moduleId : $currentVersion vs $requiredVersion"
    if ($currentVerSplitted.Length -eq $requiredVerSplitted.Length) {
        if (IsAlfa $requiredVerSplitted[2] -or IsAlfa $currentVerSplitted[2]) {
            $currentPatchVersion = $requiredPatchVersion = $currentBaseVersion = $requiredBaseVersion = ''
            if ($currentVersion -match $patchVersionRegex) {
                # current version is alfa
                $currentPatchVersion = $matches['patchVersion']
                $currentBaseVersion = "$($currentVerSplitted[0]).$($currentVerSplitted[1]).$currentPatchVersion"
            }
            else {
                $currentBaseVersion = $currentVersion
            }
            if ($requiredVersion -match $patchVersionRegex) {
                # required version is alfa
                $requiredPatchVersion = $matches['patchVersion']
                $requiredBaseVersion = "$($requiredVerSplitted[0]).$($requiredVerSplitted[1]).$requiredPatchVersion"
            }
            else {
                $requiredBaseVersion = $requiredVersion
            }
            if ([System.Version]$currentBaseVersion -ge [System.Version]$requiredBaseVersion) {
                if ($moduleId -ne 'platform') {
                    Write-Verbose "$moduleId : keeping current prerelease $currentVersion"
                    $script:packages["$moduleId"] = "$($moduleId)_$($currentVersion).zip"
                }
                else {
                    Write-Verbose "Platform: keeping current prerelease $currentVersion"
                    $script:platformVersion = "$currentVersion"
                }
            }
            else {
                if ($moduleId -ne 'platform') {
                    Write-Host "`e[33m$moduleId : upgrading to prerelease $requiredVersion (required $requiredVersion > current $currentVersion)"
                    $script:packages["$moduleId"] = "$($moduleId)_$($requiredVersion).zip"
                }
                else {
                    Write-Host "`e[33mPlatform: upgrading to prerelease $requiredVersion (required $requiredVersion > current $currentVersion)"
                    $script:platformVersion = "$requiredVersion"
                }
            }
            return
        }
        if ([System.Version]$currentVersion -ge [System.Version]$requiredVersion) {
            Write-Verbose "$moduleId : $currentVersion satisfies requirement $requiredVersion"
        }
        else {
            if ($moduleId -ne 'platform') {
                Write-Host "`e[33m$moduleId : upgrading to $requiredVersion (required $requiredVersion > current $currentVersion)"
                $packages["$moduleId"] = "$($moduleId)_$requiredVersion.zip"
            }
            else {
                Write-Host "`e[33mPlatform: upgrading to $requiredVersion (required $requiredVersion > current $currentVersion)"
                $script:platformVersion = "$requiredVersion"
            }
        }
    }
    elseif ($currentVerSplitted.Length -lt $requiredVerSplitted.Length) {
        if ($moduleId -ne 'platform') {
            Write-Host "`e[33m$moduleId : upgrading to prerelease $requiredVersion (required $requiredVersion > current $currentVersion)"
            $script:packages["$moduleId"] = "$($moduleId)_$requiredVersion.zip"
        }
        else {
            Write-Host "`e[33mPlatform: upgrading to prerelease $requiredVersion"
            $script:platformVersion = "$requiredVersion"
        }
        return
    }
    elseif ($currentVerSplitted.Length -gt $requiredVerSplitted.Length) {
        if ($moduleId -ne 'platform') {
            Write-Verbose "$moduleId : current version $currentVersion is prerelease, leaving as-is"
        }
        else {
            Write-Verbose "Platform: current version $currentVersion is prerelease, leaving as-is"
            $script:platformVersion = "$currentVersion"
        }
        return
    }
    else {
        Write-Error "Unexpected version comparison result"
        throw "Version comparison failed for module $moduleId"
    }
}

function ProcessCustomModule {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$CustomModuleId,
        [string]$CustomModuleUrl = '',
        [string]$CustomModulePath = '',
        [bool]$recursive = $false
    )
    Write-Verbose "Processing '$CustomModuleId' ..."
    if ($CustomModulePath) {
        Expand-Archive $CustomModulePath -DestinationPath "./$CustomModuleId" -Force
    }
    else {
        $CustomModuleZip = "./$($CustomModuleId).zip"
        Write-Verbose "Downloading $CustomModuleUrl to $CustomModuleZip"
        Invoke-WebRequestWithRetry -Uri $CustomModuleUrl -OutFile $CustomModuleZip
        Expand-Archive $CustomModuleZip -Force
        Write-Verbose "Removing $CustomModuleZip"
        Remove-Item -Path $CustomModuleZip
    }
    $content = Get-Content -Path $CustomModuleId/module.manifest -Raw

    # add prerelease entry to `blobPackages` hashtable
    $node = $(Select-Xml -Content $content -XPath "//module").Node
    $version = $node.version
    $versionTag = $node.'version-tag'
    if ($version -is [array]) {
        $version = $version[0]
    }
    if ($versionTag -is [array]) {
        $versionTag = $versionTag[0]
    }
    if ($versionTag -eq '') {
        $fullVersion = "$version"
    }
    else {
        $fullVersion = "$version-$versionTag"
    }

    $script:packages["$CustomModuleId"] = "$($CustomModuleId)_$($fullVersion).zip"
    if (-not $recursive) { $script:packageSources["$CustomModuleId"] = "custom" }

    # resolve dependencies for custom module
    $xmlDependency = $(Select-Xml -Content $content -XPath "//dependencies").Node.dependency
    foreach ($dependency in $xmlDependency | Where-Object { $_.optional -ne 'true' }) {
        $script:manifestDependencies += [PSCustomObject]@{ Id = "$($dependency.id)"; RequiredBy = "$CustomModuleId" }
    }

    if ($recursive -eq $true) {
        foreach ($dependency in $xmlDependency) {
            if ($script:packages.Keys -contains $dependency.id) {
                if ($script:packages["$($dependency.id)"] -match "\w._(.*).zip") {
                    CompareVersions -currentVersion $Matches[1] -requiredVersion $($dependency.version) -moduleId $($dependency.id)
                }
                else {
                    Write-Warning "Unable to parse version from packages list. Tried '$($script:packages[$dependency.id])' -match '\w._(.*).zip'"
                }
            }
            else {
                $script:packages["$($dependency.id)"] = "$($dependency.id)_$($dependency.version).zip"
                if (-not $script:packageSources.ContainsKey($dependency.id)) { $script:packageSources["$($dependency.id)"] = "dep:$CustomModuleId" }
            }
            Write-Verbose "Dependency: $($dependency.id) $($dependency.version)"
        }
        $prevPlatformVersion = $script:platformVersion
        CompareVersions -currentVersion $script:platformVersion -requiredVersion $(Select-Xml -Content $content -XPath "/module/platformVersion").Node.InnerText -moduleId 'platform'
        if ($script:platformVersion -ne $prevPlatformVersion) { $script:platformVersionSource = "dep:$CustomModuleId" }
    }
    else {
        foreach ($dependency in $xmlDependency) {
            $script:dependencyList["$($dependency.id)"] = "$($dependency.version)"
            Write-Verbose "Queued dependency: $($dependency.id) $($dependency.version)"
        }
        foreach ($incompatibility in $(Select-Xml -Content $content -XPath "/module/incompatibilities/module").Node) {
            $script:incompatibleList["$($incompatibility.id)"] = "$($incompatibility.version)"
        }
        $script:packagesProcessed += "$CustomModuleId"
        $requiredPlatformVersion = $(Select-Xml -Content $content -XPath "/module/platformVersion").Node.InnerText
        if ($script:platformVersion -ne '') {
            $prevPlatformVersion = $script:platformVersion
            CompareVersions -currentVersion $script:platformVersion -requiredVersion $requiredPlatformVersion -moduleId 'platform'
            if ($script:platformVersion -ne $prevPlatformVersion) { $script:platformVersionSource = "dep:$CustomModuleId" }
        }
        else {
            $script:platformVersion = $requiredPlatformVersion
            $script:platformVersionSource = "dep:$CustomModuleId"
        }
    }
    Remove-Item -Path ./"$CustomModuleId" -Force -Recurse
    Write-Verbose "$CustomModuleId extracted manifest removed."
}

function Invoke-WebRequestWithRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,
        [string]$OutFile,
        [int]$MaxRetries = 3,
        [int]$RetryDelaySeconds = 1
    )

    $retryCount = 0
    while ($retryCount -lt $MaxRetries) {
        try {
            if ($OutFile) {
                Invoke-WebRequest -Uri $Uri -OutFile $OutFile -TimeoutSec 15
            }
            else {
                return Invoke-WebRequest -Uri $Uri -TimeoutSec 15
            }
            return
        }
        catch {
            $retryCount++
            if ($retryCount -eq $MaxRetries) {
                Write-Error "Failed to download '$Uri' after $MaxRetries attempts: $_"
                throw
            }
            Write-Warning "Attempt $retryCount failed, retrying in $RetryDelaySeconds seconds..."
            Start-Sleep -Seconds $RetryDelaySeconds
        }
    }
}



if ([bool]$customModuleUrl -eq [bool]$customModulePath) {
    throw "Give one of -customModuleUrl and -customModulePath"
}
if ($customModulePath) {
    if (-not (Test-Path -Path $customModulePath -PathType Leaf)) {
        throw "Module zip not found: $customModulePath"
    }
    # vc-build reads the path from new-packages.json, relative to its own working directory
    $customModulePath = (Resolve-Path -Path $customModulePath).Path
}

$packages = @{}
$packageSources = @{}
$packagesProcessed = @()
$dependencyList = @{}
$incompatibleList = @{}
$manifestDependencies = @()
$platformVersion = ''
$platformVersionSource = ''
$blobPackagesUrl = "https://vc3prerelease.blob.core.windows.net/packages"

# add required module and platform versions from $requiredModulesListUrl
if ($requiredModulesListUrl -ne '') {
    Write-Host "::group::Load required modules list"
    Write-Host "Loading required modules list from $requiredModulesListUrl ..."
    $requiredModulesListContent = $(Invoke-WebRequestWithRetry -Uri $requiredModulesListUrl).Content
    $requiredModulesListJson = $requiredModulesListContent | ConvertFrom-Json
    $requiredModulesListJson | ForEach-Object {
        if ($_.Id -eq 'VirtoCommerce.Platform') {
            $platformVersion = $_.Version
            $platformVersionSource = 'PR:required'
            Write-Host "  Platform pinned to $($_.Version)"
        }
        else {
            $packages["$($_.Id)"] = "$($_.Id)_$($_.Version).zip"
            $packageSources["$($_.Id)"] = "PR:required"
            Write-Host "  $($_.Id) pinned to $($_.Version)"
        }
    }
    Write-Host "::endgroup::"
}

$edgePackages = $(Invoke-WebRequestWithRetry -Uri https://raw.githubusercontent.com/VirtoCommerce/vc-modules/refs/heads/master/modules_v3.json).Content | ConvertFrom-Json -Depth 10

# add modules from the "commerce" group
$commerceModules = $($edgePackages | Where-Object { $_.Groups -eq 'commerce' } | Select-Object -ExcludeProperty Versions).Id
foreach ($mm in $commerceModules) {
    if ($null -eq $packages["$mm"]) {
        $packages["$mm"] = "$($mm)_$($($edgePackages | Where-Object { $_.Id -eq $mm } | Select-Object -ExpandProperty Versions)[0].Version).zip"
        $packageSources["$mm"] = "edge"
    }
}

# add VirtoCommerce.Quote module required for some tests
if ($null -eq $packages["VirtoCommerce.Quote"]) {
    $packages["VirtoCommerce.Quote"] = "VirtoCommerce.Quote_$($($edgePackages | Where-Object { $_.Id -eq 'VirtoCommerce.Quote' } | Select-Object -ExpandProperty Versions)[0].Version).zip"
    $packageSources["VirtoCommerce.Quote"] = "script:fixed"
}
# add VirtoCommerce.XPickup module required for some tests
if ($null -eq $packages["VirtoCommerce.XPickup"]) {
    $packages["VirtoCommerce.XPickup"] = "VirtoCommerce.XPickup_$($($edgePackages | Where-Object { $_.Id -eq 'VirtoCommerce.XPickup' } | Select-Object -ExpandProperty Versions)[0].Version).zip"
    $packageSources["VirtoCommerce.XPickup"] = "script:fixed"
}
# add VirtoCommerce.MarketingExperienceApi module required for some tests
if ($null -eq $packages["VirtoCommerce.MarketingExperienceApi"]) {
    $packages["VirtoCommerce.MarketingExperienceApi"] = "VirtoCommerce.MarketingExperienceApi_$($($edgePackages | Where-Object { $_.Id -eq 'VirtoCommerce.MarketingExperienceApi' } | Select-Object -ExpandProperty Versions)[0].Version).zip"
    $packageSources["VirtoCommerce.MarketingExperienceApi"] = "script:fixed"
}

# process the initial first custom module
ProcessCustomModule -CustomModuleId $customModuleId -CustomModuleUrl $customModuleUrl -CustomModulePath $customModulePath

# resolve first level dependencies
foreach ($key in $dependencyList.Keys) {
    # add dep to packages
    if ($packages.Keys -contains $key) {
        if ($packages["$key"] -match "\w._(.*).zip") {
            CompareVersions -currentVersion $Matches[1] -requiredVersion $dependencyList["$key"] -moduleId $key
        }
        else {
            Write-Warning "Unable to parse version from packages list. Tried '$($packages[$key])' -match '\w._(.*).zip'"
        }
    }
    else {
        $packages["$key"] = "$($key)_$($dependencyList[$key]).zip"
        if (-not $packageSources.ContainsKey($key)) { $packageSources["$key"] = "dep:$customModuleId" }
    }
    # get dep2lev
    if ($($dependencyList["$key"].split('.')[2]) -notmatch '[A-za-z-]' -and $packagesProcessed -notcontains $key) {
        # release version
        Write-Verbose "Processing dependent module '$key' ..."

        # Always compare the platform version declared by this module, even if it has no dependencies.
        # Previously this check was nested inside `if ($deps)` / `while ($i -lt $deps.Count)`, so any
        # module with `Dependencies: null` (e.g. VirtoCommerce.Core) had its PlatformVersion silently
        # ignored, causing a lower platform version from another module to win.
        $platformVersionDep = $($edgePackages | Where-Object { $_.Id -eq $key } | Select-Object -ExpandProperty Versions)[0].PlatformVersion
        if ($platformVersionDep) {
            $prevPlatformVersion = $platformVersion
            CompareVersions -currentVersion $platformVersion -requiredVersion $platformVersionDep -moduleId 'platform'
            if ($platformVersion -ne $prevPlatformVersion) { $platformVersionSource = "dep:$key" }
        }

        $deps = $($edgePackages | Where-Object { $_.Id -eq $key } | Select-Object -ExpandProperty Versions)[0].Dependencies
        if ($deps) {
            $i = 0
            while ($i -lt $deps.Count) {
                $id = $deps[$i].Id
                $version = $deps[$i].Version
                if ($packages.Keys -contains $id) {
                    if ($packages["$id"] -match '(?<=_)(\d+\.\d+\.\d+)(?=\.zip)') {
                        CompareVersions -currentVersion $matches[0] -requiredVersion $version -moduleId $id
                    }
                }
                else {
                    $packages["$id"] = "$($id)_$($version).zip"
                    if (-not $packageSources.ContainsKey($id)) { $packageSources["$id"] = "dep:$key" }
                }
                $i += 1
            }
        }
        $packagesProcessed += "$key"
    }
    elseif ($($dependencyList["$key"].split('.')[2]) -match '[A-za-z-]' -and $packagesProcessed -notcontains $key) {
        # blob version
        Write-Verbose "Processing dependent module '$key' (prerelease) ..."
        $packagesProcessed += "$key"
        $customModuleUrl = "$blobPackagesUrl/$($key)_$($dependencyList["$key"]).zip"
        ProcessCustomModule -CustomModuleId $key -CustomModuleUrl $customModuleUrl -recursive $true
        if (-not $packageSources.ContainsKey($key)) { $packageSources[$key] = "dep:$customModuleId" }
    }
}

# resolve recursive dependencies
$attempts = 0
while ($attempts -le 10) {
    # make 10 check cycles of $packages
    $packagesCopy = @{} + $packages
    foreach ($key in $packagesCopy.Keys) {
        if ($($packages["$key"].split('.')[2]) -notmatch '[A-za-z-]' -and $packagesProcessed -notcontains $key) {
            # release version
            Write-Verbose "Processing dependent module '$key' ..."

            # Always compare the platform version declared by this module, even if it has no dependencies.
            # See note in the first-level resolution block above for the rationale.
            $depsPlatform = $($edgePackages | Where-Object { $_.Id -eq $key } | Select-Object -ExpandProperty Versions)[0].PlatformVersion
            if ($depsPlatform) {
                $prevPlatformVersion = $platformVersion
                CompareVersions -currentVersion $platformVersion -requiredVersion $depsPlatform -moduleId 'platform'
                if ($platformVersion -ne $prevPlatformVersion) { $platformVersionSource = "dep:$key" }
            }

            $deps = $($edgePackages | Where-Object { $_.Id -eq $key } | Select-Object -ExpandProperty Versions)[0].Dependencies
            if ($deps) {
                $i = 0
                while ($i -lt $deps.Count) {
                    $id = $deps[$i].Id
                    $version = $deps[$i].Version
                    if ($packages.Keys -contains $id) {
                        if ($packages["$id"] -match '(?<=_)(\d+\.\d+\.\d+)(?=\.zip)') {
                            CompareVersions -currentVersion $matches[0] -requiredVersion $version -moduleId $id
                        }
                        else {
                            CompareVersions -currentVersion $packages["$id"] -requiredVersion $version -moduleId $id
                        }
                    }
                    else {
                        $packages["$id"] = "$($id)_$($version).zip"
                        if (-not $packageSources.ContainsKey($id)) { $packageSources["$id"] = "dep:$key" }
                    }
                    $i += 1
                }
            }
            $packagesProcessed += "$key"
        }
        elseif ($($packages["$key"].split('.')[2]) -match '[A-za-z-]' -and $packagesProcessed -notcontains $key) {
            # blob version
            Write-Verbose "Processing dependent module '$key' (prerelease) ..."
            $customModuleUrl = "$blobPackagesUrl/$($key)_$($packages["$key"]).zip"
            ProcessCustomModule -CustomModuleId $key -CustomModuleUrl $customModuleUrl -recursive $true
            $packagesProcessed += "$key"
        }
    }
    $attempts += 1
}

# the platform won't load the custom module next to a module it declares incompatible
foreach ($key in $incompatibleList.Keys) {
    if ($incompatibleList["$key"] -notmatch '^(\d+\.\d+\.\d+)') {
        throw "$customModuleId declares $key incompatible with version '$($incompatibleList["$key"])', expected x.y.z"
    }
    $declaredVersion = [System.Version]$Matches[1]
    if ($packages["$key"] -notmatch '_(\d+\.\d+\.\d+)' -or [System.Version]$Matches[1] -lt $declaredVersion) {
        continue
    }
    $incompatibleVersion = $Matches[1]
    # prerelease modules are skipped: their dependencies came from their manifests
    $edgeModules = $packages.Keys | Where-Object { $_ -ne $customModuleId -and $($packages["$_"].split('.')[3]) -notmatch '[A-za-z-]' }
    $requiredBy = @($manifestDependencies | Where-Object { $_.Id -eq $key } | ForEach-Object { $_.RequiredBy })
    $requiredBy += @($edgeModules | Where-Object {
            $moduleId = $_
            $($edgePackages | Where-Object { $_.Id -eq $moduleId } | Select-Object -ExpandProperty Versions)[0].Dependencies | Where-Object { $_.Id -eq $key -and -not $_.Optional }
        })
    if ($requiredBy) {
        throw "$customModuleId declares $key incompatible, but $(($requiredBy | Sort-Object -Unique) -join ', ') require it"
    }
    Write-Host "`e[33mLeaving out $key $($incompatibleVersion): $customModuleId declares it incompatible"
    $packages.Remove($key)
    $packageSources.Remove($key)
}

# compose a packages.json file
$updatedReleaseModules = @()
$updatedBlobModules = @()

foreach ($p in $packages.Keys) {
    if ($customModulePath -and $p -eq $customModuleId) {
        # installed from the local zip, through the Local source added below
        continue
    }
    if ($($packages["$p"].split('.')[3]) -match '[A-za-z-]') {
        # blob version
        $m = [ordered]@{}
        $m.Add("Id", "$p")
        $m.Add("BlobName", "$($packages["$p"])")
        $updatedBlobModules += $m
    }
    elseif ($($packages["$p"].split('.')[3]) -match '\d+') {
        # release version
        $m = [ordered]@{}
        $m.Add("Id", "$p")
        $packages["$p"] -match '(?<=_)(\d+\.\d+\.\d+)(?=\.zip)' > $null
        $version = $Matches[0]
        $m.Add("Version", "$version")
        $updatedReleaseModules += $m
    }
}

$packagesJson = $(Invoke-WebRequestWithRetry -Uri https://raw.githubusercontent.com/VirtoCommerce/vc-modules/refs/heads/master/bundles/latest/package.json).Content | ConvertFrom-Json

# Check the case if platform version is alfa
$($packagesJson.Sources | Where-Object { $_.Name -eq 'AzureBlob' }).Modules = $updatedBlobModules
$($packagesJson.Sources | Where-Object { $_.Name -eq 'GithubReleases' }).Modules = $updatedReleaseModules
if ($customModulePath) {
    $packagesJson.Sources += [ordered]@{
        Name    = 'Local'
        Modules = @([ordered]@{ Id = $customModuleId; Path = $customModulePath })
    }
}
if ($platformVersion.split('.')[2] -match '[A-za-z-]') {
    $packagesJson | Add-Member -MemberType NoteProperty -Name "PlatformAssetUrl" -Value "$blobPackagesUrl/VirtoCommerce.Platform.$platformVersion.zip" -Force
}
else {
    $packagesJson.PlatformVersion = $platformVersion
}
# Save the changes back to the JSON file
$packagesJson | ConvertTo-Json -Depth 10 | Set-Content -Path ./new-packages.json

# Print resolution summary
Write-Host "::group::Package resolution summary"
Write-Host "Platform : $platformVersion  [$platformVersionSource]"
Write-Host ""

$summaryRows = foreach ($p in ($packages.Keys | Sort-Object)) {
    $src = if ($packageSources.ContainsKey($p)) { $packageSources[$p] } else { 'unknown' }
    if ($packages[$p] -match '(?<=_)([\d\.\-a-zA-Z]+)(?=\.zip)') {
        $ver = $Matches[1]
    } else {
        $ver = $packages[$p]
    }
    [PSCustomObject]@{ Module = $p; Version = $ver; Source = $src }
}
$summaryRows | Format-Table -AutoSize | Out-String | Write-Host

Write-Host "Release modules : $($updatedReleaseModules.Count)"
Write-Host "Blob modules    : $($updatedBlobModules.Count)"
Write-Host "::endgroup::"

# Full JSON available in verbose mode: pass -Verbose to the script to enable
Write-Verbose "Generated packages.json:"
Write-Verbose (Get-Content ./new-packages.json -Raw)

if ($SkipInstall) {
    Write-Host "`e[33m-SkipInstall set: leaving ./new-packages.json in place, not running vc-build install."
    return
}

# build VC solution
Write-Host "`e[32mPlatform and modules installation started"
# Pre-create the probing and discovery paths so vc-build doesn't emit
# "Discovery path not found" / "Probing path not found" warnings on the first
# invocation — GH Actions surfaces those as workflow annotations.
New-Item -Path ./publish/app_data/modules -ItemType Directory -Force | Out-Null
New-Item -Path ./publish/modules -ItemType Directory -Force | Out-Null
vc-build install --package-manifest-path ./new-packages.json `
    --probing-path ./publish/app_data/modules `
    --discovery-path ./publish/modules `
    --root ./publish `
    --skip-dependency-solving
# Fail here: the caller runs docker build next, which resets $LASTEXITCODE, so a failed
# install would otherwise go on to an image without the platform and a 15-minute wait.
if ($LASTEXITCODE -ne 0) {
    Write-Host "::error::vc-build install failed (exit code $LASTEXITCODE)"
    exit $LASTEXITCODE
}

Get-ChildItem * -Include *packages.json -Recurse | Remove-Item -Verbose
