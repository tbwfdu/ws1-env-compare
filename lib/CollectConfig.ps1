Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

# Configuration-only collection for one UEM environment. Reuses the WS1
# Brownfield Probe's own building blocks (auth, Org Group lookup, the Org Group
# hierarchy walk and the blueprint extraction) and nothing else:
# no health checks, device facts, external network tests or terminal UI.
# Read-only, like the probe: every call is a GET apart from the OAuth token
# request.

$script:ProbeLib = Join-Path $PSScriptRoot '../probe/lib'
. (Join-Path $script:ProbeLib 'Common.ps1')
. (Join-Path $script:ProbeLib 'OrgTopology.ps1')
. (Join-Path $script:ProbeLib 'ExtractBlueprint.ps1')
. (Join-Path $script:ProbeLib 'Eula.ps1')

function Get-ConfigValue {
    param($Object, [string[]] $Path)
    $cur = $Object
    foreach ($p in $Path) {
        if ($null -eq $cur) { return $null }
        $cur = if ($cur -is [System.Collections.IDictionary]) { $cur[$p] } else { Get-PropOrNull $cur $p }
    }
    return $cur
}

# Turns either config shape into the probe-shaped object Common.ps1 expects:
#  - the compare tool's own minimal shape (apiUrl / groupId / auth)
#  - a full WS1 Brownfield Probe config (tenant / auth.uem / options), so
#    existing probe configs keep working unchanged.
function ConvertTo-ProbeConfig {
    param([Parameter(Mandatory)] $Config, [string] $SourcePath)

    $isProbeShape = $null -ne (Get-ConfigValue $Config @('tenant'))
    $apiUrl  = if ($isProbeShape) { Get-ConfigValue $Config @('tenant', 'apiUrl') } else { Get-ConfigValue $Config @('apiUrl') }
    $og      = if ($isProbeShape) { Get-ConfigValue $Config @('tenant', 'organizationGroup') } else { Get-ConfigValue $Config @('groupId') }
    $auth    = if ($isProbeShape) { Get-ConfigValue $Config @('auth', 'uem') } else { Get-ConfigValue $Config @('auth') }
    $options = Get-ConfigValue $Config @('options')

    $where = if ($SourcePath) { " in $SourcePath" } else { '' }
    if (-not $apiUrl) { throw "apiUrl is missing$where (the UEM REST API host, e.g. https://asXXXX.awmdm.com)." }
    if (-not $og)     { throw "groupId is missing$where (the Group ID string from UEM Console > Groups & Settings > Groups > Organization Groups > Details)." }
    if (-not $auth)   { throw "auth is missing$where." }

    $opt = {
        param([string] $Name, $Default)
        $v = Get-ConfigValue $options @($Name)
        if ($null -eq $v) { $Default } else { $v }
    }

    [pscustomobject]@{
        tenant  = [pscustomobject]@{ apiUrl = [string]$apiUrl; organizationGroup = [string]$og }
        auth    = [pscustomobject]@{
            uem = [pscustomobject]@{
                mode  = [string](Get-ConfigValue $auth @('mode'))
                oauth = [pscustomobject]@{
                    tokenUrl     = [string](Get-ConfigValue $auth @('oauth', 'tokenUrl'))
                    clientId     = [string](Get-ConfigValue $auth @('oauth', 'clientId'))
                    clientSecret = [string](Get-ConfigValue $auth @('oauth', 'clientSecret'))
                }
                basic = [pscustomobject]@{
                    username   = [string](Get-ConfigValue $auth @('basic', 'username'))
                    password   = [string](Get-ConfigValue $auth @('basic', 'password'))
                    tenantCode = [string](Get-ConfigValue $auth @('basic', 'tenantCode'))
                }
            }
            intelligence = [pscustomobject]@{ enabled = $false }
            access       = [pscustomobject]@{ enabled = $false }
        }
        options = [pscustomobject]@{
            verbose               = [bool](& $opt 'verbose' $false)
            httpTimeoutSeconds    = [int](& $opt 'httpTimeoutSeconds' 60)
            includeChildOgs       = [bool](& $opt 'includeChildOgs' $true)
            maxOrgGroupDepth      = [int](& $opt 'maxOrgGroupDepth' 6)
            maxChildOrgGroups     = [int](& $opt 'maxChildOrgGroups' 300)
            maxTotalOrgGroupNodes = [int](& $opt 'maxTotalOrgGroupNodes' 2000)
        }
    }
}

# Terminal framing for the license, so it's unmistakably a license agreement
# and not ordinary tool output: a boxed LICENSE AGREEMENT banner, the text
# inside a yellow left rule with "LICENSE AGREEMENT" on every page header,
# an explicit end marker, and a boxed accept/decline question.
$script:LicenseColor = 'Yellow'

function Get-LicenseBoxWidth {
    $w = (Get-EulaConsoleSize).Width
    [Math]::Max(40, [Math]::Min($w - 2, 84))
}

$script:LicenseRows = 0

# Draws a complete box. -Title goes into the top edge; -Prewrapped skips
# re-wrapping lines that were already wrapped to the box's inner width.
function Write-LicenseBox {
    param([string[]] $Lines, [string] $Title, [ConsoleColor] $Color = $script:LicenseColor, [switch] $Heavy, [switch] $Prewrapped)
    $width = Get-LicenseBoxWidth
    $inner = $width - 4
    $c = if ($Heavy) { @{ tl = '╔'; tr = '╗'; bl = '╚'; br = '╝'; h = '═'; v = '║' } } else { @{ tl = '┌'; tr = '┐'; bl = '└'; br = '┘'; h = '─'; v = '│' } }
    if ($Title) {
        $lead = "$($c.h)$($c.h) $Title "
        Write-Host ($c.tl + $lead + ($c.h * [Math]::Max(0, $width - 2 - $lead.Length)) + $c.tr) -ForegroundColor $Color
    } else {
        Write-Host ($c.tl + ($c.h * ($width - 2)) + $c.tr) -ForegroundColor $Color
    }
    $rows = 2
    foreach ($line in $Lines) {
        $parts = if ($Prewrapped -or $line -eq '') { @($line) } else { Format-EulaLines -Text $line -Width $inner }
        foreach ($part in $parts) {
            Write-Host "$($c.v) " -ForegroundColor $Color -NoNewline
            Write-Host ([string]$part).PadRight($inner) -NoNewline
            Write-Host " $($c.v)" -ForegroundColor $Color
            $rows++
        }
    }
    Write-Host ($c.bl + ($c.h * ($width - 2)) + $c.br) -ForegroundColor $Color
    $script:LicenseRows += $rows
}

function Write-LicenseBanner {
    param([string] $LicensePath)
    $script:LicenseRows = 0
    Write-Host ''
    Write-LicenseBox -Heavy -Lines @(
        'LICENSE AGREEMENT'
        ''
        "$($script:EULA_TITLE)  (version $($script:EULA_VERSION))"
        ''
        'WS1 Environment Compare is built on the WS1 Brownfield Probe, an Omnissa Fling. You must read and accept this license agreement before the tool runs. Nothing has been read or collected, and no tenant has been contacted.'
    )
    # Labels in the license colour, values in the terminal's own foreground
    # colour, so both stay legible on light and dark backgrounds.
    Write-Host '  Full text: ' -ForegroundColor $script:LicenseColor -NoNewline
    Write-Host $LicensePath
    Write-Host '  Also published at: ' -ForegroundColor $script:LicenseColor -NoNewline
    Write-Host $script:EULA_SOURCE_URL
    Write-Host ''
    $script:LicenseRows += 4
}

# Shows the Omnissa Flings License Agreement on every run and asks for
# acceptance each time; an earlier acceptance never skips it. Uses the probe's
# own Eula.ps1 helpers for wrapping, hashing and recording, but not its
# Confirm-EulaAcceptance, which returns early once an acceptance is recorded.
# Acceptance is still recorded (same file and format as the probe) as a record
# of when it was last accepted. Returns $true only when accepted.
function Confirm-CompareEula {
    param([switch] $AcceptEula)

    $licensePath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../probe/OMNISSA_FLINGS_LICENSE.txt'))
    if (-not (Test-Path -LiteralPath $licensePath)) {
        throw "License file not found: $licensePath. Restore OMNISSA_FLINGS_LICENSE.txt into probe/ before running."
    }
    $text = Get-Content -Raw -LiteralPath $licensePath -Encoding utf8
    $hash = Get-EulaTextHash -Text $text
    $size = Get-EulaConsoleSize
    $lines = Format-EulaLines -Text $text -Width ((Get-LicenseBoxWidth) - 4)
    $interactive = -not [Console]::IsInputRedirected

    # The agreement uses typographic quotes and the frame uses box-drawing
    # characters; make sure both render on a console that isn't already UTF-8.
    $prevEncoding = $null
    try { $prevEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.UTF8Encoding]::new() } catch { }
    try {
        # Give the agreement the whole screen when someone is at the keyboard.
        if ($interactive -and -not $AcceptEula) { try { Clear-Host } catch { } }
        Write-LicenseBanner -LicensePath $licensePath

        if ($AcceptEula -or -not $interactive) {
            # Unattended: print the whole agreement in one go, no paging.
            Write-LicenseBox -Prewrapped -Title 'LICENSE AGREEMENT' -Lines ($lines + @('', '-- END OF LICENSE AGREEMENT --'))
            Write-Host ''
            if (-not $AcceptEula) {
                throw "The $($script:EULA_TITLE) must be accepted to continue, and input is redirected so it can't be asked for. Read the agreement above, then re-run with -AcceptEula to accept it."
            }
            Write-Host "LICENSE ACCEPTED via -AcceptEula: $($script:EULA_TITLE) (version $($script:EULA_VERSION))." -ForegroundColor Green
            Write-Host ''
            Save-EulaAcceptance -StatePath (Get-EulaStatePath) -Hash $hash -Method 'switch' | Out-Null
            return $true
        }

        # Paged. Every page is a full box: top and bottom edges plus the
        # prompt line take 3 rows. The first page also shares the screen with
        # the banner, so it's shorter and the banner stays visible above it.
        $chrome = 3
        $later = [Math]::Max(8, $size.Height - $chrome - 1)
        $first = [Math]::Max(6, $size.Height - $chrome - 1 - $script:LicenseRows)
        $starts = [System.Collections.Generic.List[int]]::new()
        $pos = 0
        while ($pos -lt $lines.Count) { $starts.Add($pos); $pos += $(if ($starts.Count -eq 1) { $first } else { $later }) }
        $pages = $starts.Count
        for ($p = 0; $p -lt $pages; $p++) {
            $from = $starts[$p]
            $to = if ($p + 1 -lt $pages) { $starts[$p + 1] - 1 } else { $lines.Count - 1 }
            $isLast = $p -eq $pages - 1
            $body = @($lines[$from..$to])
            if ($isLast) { $body += @('', '-- END OF LICENSE AGREEMENT --') }
            Write-LicenseBox -Prewrapped -Title "LICENSE AGREEMENT · page $($p + 1) of $pages" -Lines $body
            if ($isLast) { break }
            $resp = Read-Host "  License page $($p + 1) of $pages. Press Enter for the next page, or A to show the rest"
            if ("$resp".Trim() -match '^(?i)a') {
                $rest = @($lines[$starts[$p + 1]..($lines.Count - 1)]) + @('', '-- END OF LICENSE AGREEMENT --')
                Write-LicenseBox -Prewrapped -Title "LICENSE AGREEMENT · pages $($p + 2) to $pages" -Lines $rest
                break
            }
        }
        Write-Host ''
        Clear-EulaKeyBuffer

        Write-LicenseBox -Heavy -Lines @(
            "Do you accept the terms of the $($script:EULA_TITLE)?"
            ''
            'Type YES to accept and continue, or NO to decline and exit.'
        )
        $accepted = $null
        while ($null -eq $accepted) {
            $answer = "$(Read-Host '  Accept the license agreement? (YES/NO)')".Trim()
            if ($answer -ieq 'yes') { $accepted = $true }
            elseif ($answer -ieq 'no') { $accepted = $false }
            else { Write-Host '  Please type YES or NO.' -ForegroundColor Yellow }
        }
    } finally {
        if ($prevEncoding) { try { [Console]::OutputEncoding = $prevEncoding } catch { } }
    }

    Write-Host ''
    if ($accepted) {
        Save-EulaAcceptance -StatePath (Get-EulaStatePath) -Hash $hash -Method 'interactive' | Out-Null
        Write-Host "LICENSE ACCEPTED: $($script:EULA_TITLE) (version $($script:EULA_VERSION))." -ForegroundColor Green
        Write-Host ''
        return $true
    }
    Write-Host 'LICENSE NOT ACCEPTED. Nothing was read or collected and no tenant was contacted.' -ForegroundColor Yellow
    return $false
}

# Collects one environment and writes a snapshot file in the same shape the
# probe writes (rawBlueprintData + organizationGroupTree + errors), so the
# report reads probe output and snapshots alike. Returns the snapshot path.
function Invoke-ConfigCollection {
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,
        [Parameter(Mandatory)] [string] $OutputPath,
        [string] $Label,
        [switch] $Quiet
    )

    $raw = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
    $cfg = ConvertTo-ProbeConfig -Config $raw -SourcePath $ConfigPath
    $ctx = New-ProbeContext -Config $cfg
    $say = { param([string] $m) if (-not $Quiet) { Write-Host "  $m" } }

    & $say "Authenticating to $($cfg.tenant.apiUrl) ($($cfg.auth.uem.mode))"
    $null = Initialize-Ws1Auth -Ctx $ctx
    try {
        $ctx.Org = Resolve-OrganizationGroup -Ctx $ctx -Identifier $cfg.tenant.organizationGroup
    } catch {
        # The probe's message names its own config path; point at this tool's field instead.
        throw ($_.Exception.Message -replace 'tenant\.organizationGroup', "groupId (in $ConfigPath)")
    }
    & $say "Org Group: $($ctx.Org.Name) ($($ctx.Org.GroupId), id $($ctx.Org.Id))"

    # UEM version, so the page can show when environments differ in version
    # (endpoints, and so collectable categories, vary between versions).
    $uemVersion = $null
    try {
        $info = Invoke-Ws1Uem -Ctx $ctx -Path '/API/system/info' -Accept 'application/json;version=1'
        foreach ($k in 'ProductVersion', 'productVersion', 'product_version', 'Version', 'version') {
            $v = Get-PropOrNull $info $k
            if ($v) { $uemVersion = [string]$v; break }
        }
    } catch { }
    & $say ("UEM version: " + $(if ($uemVersion) { $uemVersion } else { 'Data unavailable' }))

    if ($cfg.options.includeChildOgs) {
        & $say 'Walking the Org Group hierarchy...'
        try {
            $ctx.OrgTopology = Get-OrganizationGroupTree -Ctx $ctx -RootOg $ctx.Org `
                -MaxDepth $cfg.options.maxOrgGroupDepth `
                -MaxChildrenPerNode $cfg.options.maxChildOrgGroups `
                -MaxTotalNodes $cfg.options.maxTotalOrgGroupNodes
        } catch {
            Write-Host "  Org Group hierarchy skipped: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    & $say 'Extracting configuration...'
    $null = Invoke-BlueprintExtractionProbes -Ctx $ctx

    # One line per category, from the top Org Group's inventory (where fetch
    # errors are recorded); the extraction rows are the fallback when the
    # hierarchy wasn't collected.
    $describe = {
        param([string] $errText)
        if ($errText -match '\b(401|403)\b') { "no permission ($($Matches[1])): the API client's admin role can't read this" }
        elseif ($errText -like "*$($script:EndpointMissingMarker)*") { 'not available on this UEM version' }
        else { "failed: $errText" }
    }
    $resources = if ($ctx.OrgTopology) { Get-PropOrNull $ctx.OrgTopology 'resources' } else { $null }
    if ($resources -is [System.Collections.IDictionary]) {
        foreach ($key in $resources.Keys) {
            $entry = $resources[$key]
            if ($entry.unsupported) { Write-Host ("    {0,-26} not available on this UEM version" -f $key) -ForegroundColor Yellow }
            elseif ($entry.error) { Write-Host ("    {0,-26} {1}" -f $key, (& $describe $entry.error)) -ForegroundColor Yellow }
            else { & $say ("  {0,-26} {1}" -f $key, $entry.count) }
        }
    } else {
        $groupId = [string]$ctx.Org.GroupId
        foreach ($id in $ctx.Results.healthChecks.Keys) {
            $row = $ctx.Results.healthChecks[$id]
            $name = $id -replace '^Extract-', '' -replace "-$([regex]::Escape($groupId))$", ''
            $failed = $ctx.Errors | Where-Object { $_.id -eq $id }
            if ($failed) { Write-Host ("    {0,-26} {1}" -f $name, (& $describe $failed[0].message)) -ForegroundColor Yellow }
            else { & $say ("  {0,-26} {1}" -f $name, $(if ($row.value) { $row.value } else { $row.notes })) }
        }
    }

    $doc = [ordered]@{
        schemaVersion         = '1.0.0'
        kind                  = 'ws1-config-snapshot'
        generatedAt           = (Get-Date).ToUniversalTime().ToString('o')
        runner                = [ordered]@{
            host      = [Environment]::MachineName
            user      = [Environment]::UserName
            os        = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'macOS' } elseif ($IsLinux) { 'Linux' } else { 'Unknown' }
            psVersion = $PSVersionTable.PSVersion.ToString()
        }
        tenant                = [ordered]@{ apiUrl = $cfg.tenant.apiUrl; groupId = $cfg.tenant.organizationGroup }
        organizationGroup     = [ordered]@{ name = $ctx.Org.Name; groupId = $ctx.Org.GroupId; id = $ctx.Org.Id; uuid = $ctx.Org.Uuid }
        uemVersion            = $uemVersion
        rawBlueprintData      = if ($ctx.Metadata.ContainsKey('RawBlueprintData')) { $ctx.Metadata['RawBlueprintData'] } else { $null }
        organizationGroupTree = $ctx.OrgTopology
        skippedChecks         = $ctx.SkippedChecks
        errors                = $ctx.Errors
    }

    $dir = Split-Path -Parent $OutputPath
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $doc | ConvertTo-Json -Depth 30 | Set-Content -Path $OutputPath -Encoding UTF8
    return $OutputPath
}
