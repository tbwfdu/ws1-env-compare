Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

# ──────────────────────────── Context + Output ────────────────────────────

function New-ProbeContext {
    param([Parameter(Mandatory)] [pscustomobject] $Config)

    $tokens = [ordered]@{ uem = $null; intelligence = $null; access = $null }
    [pscustomobject]@{
        Config        = $Config
        Tokens        = $tokens
        Org           = $null
        OrgTopology   = $null
        Metadata      = @{}
        Results       = [ordered]@{ healthChecks = [ordered]@{}; deviceFacts = [ordered]@{} }
        ManualChecks  = [System.Collections.Generic.List[object]]::new()
        SkippedChecks = [System.Collections.Generic.List[object]]::new()
        Errors        = [System.Collections.Generic.List[object]]::new()
        Tui           = $null
        Stats         = @{ run = 0; ok = 0; failed = 0; manual = 0; info = 0; na = 0; error = 0 }
        Verbose       = [bool]$Config.options.verbose
    }
}

function Write-Info {
    param([string] $Message, [switch] $Quiet)
    if (-not $Quiet) { Write-Host "[probe] $Message" }
}

function Write-Verbose2 {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $Message)
    if (-not $Ctx.Verbose) { return }
    if ($Ctx.Tui) {
        Write-TuiVerbose -Tui $Ctx.Tui -Message $Message
    } else {
        Write-Host "[probe:debug] $Message" -ForegroundColor DarkGray
    }
}

# ──────────────────────────── Metadata ────────────────────────────

# Loads the consolidated probe-metadata.json (built from the engine's
# brownfield reference JSONs). Returns a hashtable keyed by V### with
# activity / component / desc / success / path fields, used to enrich
# every output row so reading the JSON is self-explanatory without
# cross-referencing the engine schema.
function Initialize-ProbeMetadata {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $Path)
    if (-not $Path -or -not (Test-Path $Path)) {
        Write-Info "  metadata: probe-metadata.json not found at $Path; rows will not include descriptions"
        return
    }
    $raw = Get-Content -Raw $Path | ConvertFrom-Json
    $map = @{}
    foreach ($p in $raw.PSObject.Properties) { $map[$p.Name] = $p.Value }
    $Ctx.Metadata = $map
}

# Returns the raw (uncompressed) items OrgTopology.ps1's root-node tree walk
# already fetched for a category, or $null if nothing is cached -- lets
# ExtractBlueprint.ps1's full blueprint export and DeviceFacts.ps1's
# V355/V356/V036 health checks reuse that single fetch instead of re-querying
# WS1 for the exact same root-OG data a second (or third) time, a duplication
# found and consolidated 2026-07-24. Added under $Ctx.Metadata['RawBlueprintData']
# by OrgTopology.ps1's New-TreeNode (-IsRoot only -- see its doc comment),
# keyed by root OG GroupId then PascalCase category name (SmartGroups,
# DeviceProfiles, Scripts, ...). Returns $null (not an empty array) whenever
# org-topology collection was disabled, failed before reaching this category,
# or ran against a different OG -- callers should fall back to their own
# independent fetch in that case, never treat $null as "confirmed empty."
function Get-CachedRawItems {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OgGroupId,
        [Parameter(Mandatory)] [string] $Category
    )
    if (-not $Ctx.Metadata.ContainsKey('RawBlueprintData')) { return $null }
    $byOg = $Ctx.Metadata['RawBlueprintData']
    if (-not $byOg.Contains($OgGroupId)) { return $null }
    $entry = $byOg[$OgGroupId]
    if ($entry -is [System.Collections.IDictionary] -and $entry.Contains($Category)) {
        # The leading comma prevents PowerShell's pipeline output from
        # enumerating/unrolling the cached array -- without it, a genuinely
        # empty cached category (0 real items) collapses to $null on return,
        # indistinguishable from "nothing cached at all" and defeating the
        # whole point of this function's null-vs-empty contract.
        return ,$entry[$Category]
    }
    $null
}

# Returns the metadata block for an ID, or $null if not found.
function Get-ProbeMetadata {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id)
    if ($Ctx.Metadata.ContainsKey($Id)) { return $Ctx.Metadata[$Id] }
    $null
}

function Get-ProbeName {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id)
    $md = Get-ProbeMetadata -Ctx $Ctx -Id $Id
    if ($md) {
        $a = Get-PropOrNull $md 'activity'
        if ($a) { return $a }
    }
    $Id
}

function Get-ProbeCategory {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id)
    $md = Get-ProbeMetadata -Ctx $Ctx -Id $Id
    if ($md) {
        $c = Get-PropOrNull $md 'category'
        if ($c) { return $c }
    }
    'Uncategorised'
}

function Get-HostInfo {
    @{
        host       = [Environment]::MachineName
        user       = [Environment]::UserName
        os         = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'macOS' } elseif ($IsLinux) { 'Linux' } else { 'Unknown' }
        psVersion  = $PSVersionTable.PSVersion.ToString()
    }
}

function Get-ProbeCount {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx)
    $Ctx.Metadata.Keys.Count
}

# Closes the currently-open Tui category (if any) and opens a new one if the
# probe's metadata category differs. Called from the Add-* functions before
# they record their result. No-op when Tui is null or when category matches.
function Switch-TuiCategoryForProbe {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id)
    if (-not $Ctx.Tui) { return }
    $cat = Get-ProbeCategory -Ctx $Ctx -Id $Id
    if ($Ctx.Tui.OpenCategory -ne $cat) {
        # Compute total for the new category from metadata for this run
        $total = 0
        foreach ($k in $Ctx.Metadata.Keys) {
            $md = $Ctx.Metadata[$k]
            $c = Get-PropOrNull $md 'category'
            if ($c -eq $cat) { $total++ }
        }
        Start-TuiCategory -Tui $Ctx.Tui -Name $cat -Total $total
    }
}

# ──────────────────────────── Auth ────────────────────────────

function Get-Ws1OAuthToken {
    param(
        [Parameter(Mandatory)] [string] $TokenUrl,
        [Parameter(Mandatory)] [string] $ClientId,
        [Parameter(Mandatory)] [string] $ClientSecret
    )

    $body = @{ grant_type = 'client_credentials'; client_id = $ClientId; client_secret = $ClientSecret }
    $resp = Invoke-RestMethod -Method Post -Uri $TokenUrl -Body $body -ContentType 'application/x-www-form-urlencoded'
    $resp.access_token
}

function Initialize-Ws1Auth {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx)

    $auth = $Ctx.Config.auth.uem
    if ($auth.mode -eq 'oauth') {
        $o = $auth.oauth
        if (-not $o.clientId -or $o.clientId -like '*REPLACE*') {
            throw "UEM OAuth credentials not configured (auth.uem.oauth.clientId)."
        }
        $Ctx.Tokens.uem = @{ kind = 'oauth'; token = (Get-Ws1OAuthToken -TokenUrl $o.tokenUrl -ClientId $o.clientId -ClientSecret $o.clientSecret) }
    }
    elseif ($auth.mode -eq 'basic') {
        $b = $auth.basic
        if (-not $b.username -or -not $b.tenantCode) {
            throw "UEM Basic auth not configured (auth.uem.basic.username / tenantCode)."
        }
        $pair = [Text.Encoding]::UTF8.GetBytes("$($b.username):$($b.password)")
        $Ctx.Tokens.uem = @{
            kind        = 'basic'
            authHeader  = "Basic " + [Convert]::ToBase64String($pair)
            tenantCode  = $b.tenantCode
        }
    }
    else {
        throw "Unknown UEM auth mode: $($auth.mode)"
    }

    if ($Ctx.Config.auth.intelligence.enabled) {
        $i = $Ctx.Config.auth.intelligence
        $Ctx.Tokens.intelligence = @{ kind = 'oauth'; token = (Get-Ws1OAuthToken -TokenUrl $i.tokenUrl -ClientId $i.clientId -ClientSecret $i.clientSecret) }
    }
    if ($Ctx.Config.auth.access.enabled) {
        $a = $Ctx.Config.auth.access
        $Ctx.Tokens.access = @{ kind = 'oauth'; token = (Get-Ws1OAuthToken -TokenUrl $a.tokenUrl -ClientId $a.clientId -ClientSecret $a.clientSecret) }
    }
}

# ──────────────────────────── API clients ────────────────────────────

function Invoke-Ws1Uem {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Path,
        [string] $Method = 'GET',
        [object] $Body = $null,
        [string] $Accept = 'application/json;version=2'
    )

    $base = $Ctx.Config.tenant.apiUrl.TrimEnd('/')
    $url  = "$base$Path"
    $headers = @{ Accept = $Accept }
    $tk = $Ctx.Tokens.uem
    if ($tk.kind -eq 'oauth') { $headers['Authorization'] = "Bearer $($tk.token)" }
    else {
        $headers['Authorization'] = $tk.authHeader
        $headers['aw-tenant-code'] = $tk.tenantCode
    }
    
    $timeout = if ($Ctx.Config.options.httpTimeoutSeconds) { [int]$Ctx.Config.options.httpTimeoutSeconds } else { 300 }

    Write-Verbose2 -Ctx $Ctx -Message "UEM $Method $url"
    
    try {
        if ($Body) {
            $jsonBody = ($Body | ConvertTo-Json -Depth 10)
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -Body $jsonBody -ContentType 'application/json' -TimeoutSec $timeout
        } else {
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -TimeoutSec $timeout
        }
        Write-Verbose2 -Ctx $Ctx -Message "UEM $Method $url -> SUCCESS"
        return $resp
    } catch {
        $errorMsg = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $errorMsg += " | Body: $($_.ErrorDetails.Message)" }
        Write-Verbose2 -Ctx $Ctx -Message "UEM $Method $url -> FAILED: $errorMsg"
        throw
    }
}

function Invoke-Ws1Intelligence {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Path, [string] $Method = 'GET', [object] $Body = $null)

    if (-not $Ctx.Tokens.intelligence) { throw "Intelligence not configured." }
    $base = $Ctx.Config.auth.intelligence.apiUrl.TrimEnd('/')
    $url  = "$base$Path"
    $headers = @{ Accept = 'application/json'; Authorization = "Bearer $($Ctx.Tokens.intelligence.token)" }
    $timeout = if ($Ctx.Config.options.httpTimeoutSeconds) { [int]$Ctx.Config.options.httpTimeoutSeconds } else { 300 }
    
    Write-Verbose2 -Ctx $Ctx -Message "INTEL $Method $url"
    
    try {
        if ($Body) {
            $jsonBody = ($Body | ConvertTo-Json -Depth 10)
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -Body $jsonBody -ContentType 'application/json' -TimeoutSec $timeout
        } else {
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -TimeoutSec $timeout
        }
        Write-Verbose2 -Ctx $Ctx -Message "INTEL $Method $url -> SUCCESS"
        return $resp
    } catch {
        $errorMsg = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $errorMsg += " | Body: $($_.ErrorDetails.Message)" }
        Write-Verbose2 -Ctx $Ctx -Message "INTEL $Method $url -> FAILED: $errorMsg"
        throw
    }
}

function Invoke-Ws1Access {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Path,
        [string] $Method = 'GET',
        [object] $Body   = $null,
        [string] $Accept = 'application/json'
    )

    if (-not $Ctx.Tokens.access) { throw "Access not configured." }
    $base = $Ctx.Config.tenant.accessTenantUrl.TrimEnd('/')
    $url  = "$base$Path"
    $headers = @{ Accept = $Accept; Authorization = "HZN $($Ctx.Tokens.access.token)" }
    $timeout = if ($Ctx.Config.options.httpTimeoutSeconds) { [int]$Ctx.Config.options.httpTimeoutSeconds } else { 300 }
    
    Write-Verbose2 -Ctx $Ctx -Message "ACCESS $Method $url (Accept=$Accept)"
    
    try {
        if ($Body) {
            $jsonBody = ($Body | ConvertTo-Json -Depth 10)
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -Body $jsonBody -ContentType 'application/json' -TimeoutSec $timeout
        } else {
            $resp = Invoke-RestMethod -Uri $url -Method $Method -Headers $headers -TimeoutSec $timeout
        }
        Write-Verbose2 -Ctx $Ctx -Message "ACCESS $Method $url -> SUCCESS"
        return $resp
    } catch {
        $errorMsg = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $errorMsg += " | Body: $($_.ErrorDetails.Message)" }
        Write-Verbose2 -Ctx $Ctx -Message "ACCESS $Method $url -> FAILED: $errorMsg"
        throw
    }
}

# ──────────────────────────── Organization Group lookup ──────────────────

function Get-PropOrNull {
    param($Object, [string] $Name)
    if ($null -eq $Object) { return $null }
    $props = $Object.PSObject.Properties
    if ($null -eq $props) { return $null }
    if ($props.Name -contains $Name) { return $Object.$Name }
    $null
}

function Resolve-OrganizationGroup {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string]         $Identifier
    )

    $enc = [uri]::EscapeDataString($Identifier)
    $queries = @(
        "/API/system/groups/search?searchtext=$enc",
        "/API/system/groups/search?name=$enc",
        "/API/system/groups/search?groupid=$enc"
    )

    $candidates = @()
    $diag = [System.Collections.Generic.List[string]]::new()

    foreach ($q in $queries) {
        try {
            $r = Invoke-Ws1Uem -Ctx $Ctx -Path $q -Accept 'application/json;version=2'
            $items = Get-PropOrNull $r 'OrganizationGroups'
            if ($null -eq $items) { $items = Get-PropOrNull $r 'LocationGroups' }
            $count = if ($items) { @($items).Count } else { 0 }
            $diag.Add("  $q -> $count result(s)")
            if ($count -gt 0) { $candidates += @($items); break }
        } catch {
            $diag.Add("  $q -> error: $($_.Exception.Message)")
        }
    }

    if ($candidates.Count -eq 0) {
        $detail = "`n" + ($diag -join "`n")
        throw "No Organization Group found matching '$Identifier'. Confirm tenant.organizationGroup is the unique Group ID *string* from UEM Console > Groups & Settings (e.g. 'customercorp', not the numeric internal ID), and that the client has scope to read OGs.$detail"
    }

    $needle = $Identifier.ToLower()
    $exactGroupId = @($candidates | Where-Object {
        $g = Get-PropOrNull $_ 'GroupId'
        $g -and ([string]$g).ToLower() -eq $needle
    })
    $exactName = @($candidates | Where-Object {
        $n = Get-PropOrNull $_ 'Name'
        $n -and ([string]$n).ToLower() -eq $needle
    })

    $picked = $null
    if     ($exactGroupId.Count -eq 1) { $picked = $exactGroupId[0] }
    elseif ($exactName.Count    -eq 1) { $picked = $exactName[0]    }
    elseif ($candidates.Count   -eq 1) { $picked = $candidates[0]   }

    if (-not $picked) {
        $list = ($candidates | Select-Object -First 10 | ForEach-Object {
            $n = Get-PropOrNull $_ 'Name'
            $g = Get-PropOrNull $_ 'GroupId'
            "$n [GroupID=$g]"
        }) -join '; '
        throw "Multiple Organization Groups match '$Identifier': $list. Set tenant.organizationGroup to the unique Group ID string."
    }

    $idRaw = Get-PropOrNull $picked 'Id'
    $idValue =
        if ($null -ne $idRaw -and $idRaw -is [pscustomobject]) {
            $v = Get-PropOrNull $idRaw 'Value'
            if ($null -ne $v) { [int]$v } else { 0 }
        }
        elseif ($null -ne (Get-PropOrNull $picked 'LocationGroupId')) {
            [int](Get-PropOrNull $picked 'LocationGroupId')
        }
        elseif ($null -ne $idRaw) { [int]$idRaw }
        else { 0 }

    [pscustomobject]@{
        Name    = (Get-PropOrNull $picked 'Name')
        GroupId = (Get-PropOrNull $picked 'GroupId')
        Id      = $idValue
        Uuid    = (Get-PropOrNull $picked 'Uuid')
    }
}

# ──────────────────────────── External probes ────────────────────────────

function Test-HttpReachable {
    param(
        [Parameter(Mandatory)] [string] $Url,
        [int[]] $AcceptCodes = @(200, 401, 403),
        [int] $TimeoutSec = 15
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = Invoke-WebRequest -Uri $Url -Method Head -TimeoutSec $TimeoutSec -SkipHttpErrorCheck -MaximumRedirection 5
        $sw.Stop()
        $code = [int]$resp.StatusCode
        @{ ok = ($AcceptCodes -contains $code); code = $code; latencyMs = $sw.ElapsedMilliseconds; reason = $resp.StatusDescription }
    } catch {
        $sw.Stop()
        @{ ok = $false; code = 0; latencyMs = $sw.ElapsedMilliseconds; reason = $_.Exception.Message }
    }
}

function Test-DnsSrv {
    param([Parameter(Mandatory)] [string] $Name)

    if ($IsWindows) {
        try {
            $r = Resolve-DnsName -Type SRV -Name $Name -ErrorAction Stop |
                Where-Object { $_.Type -eq 'SRV' } |
                Select-Object -First 5
            if ($r) { return @{ ok = $true; targets = ($r | ForEach-Object { "$($_.NameTarget):$($_.Port)" }) } }
            return @{ ok = $false; reason = 'No SRV records returned' }
        } catch { return @{ ok = $false; reason = $_.Exception.Message } }
    }
    $dig = Get-Command dig -ErrorAction SilentlyContinue
    if (-not $dig) { return @{ ok = $false; reason = 'dig not available'; manual = $true } }
    try {
        $out = & dig +short SRV $Name 2>$null
        if ($out) { return @{ ok = $true; targets = @($out) } }
        return @{ ok = $false; reason = 'No SRV records returned' }
    } catch { return @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-SslCertificate {
    param([Parameter(Mandatory)] [string] $HostName, [int] $Port = 443, [int] $TimeoutMs = 5000)
    try {
        $tcp = [Net.Sockets.TcpClient]::new()
        $iar = $tcp.BeginConnect($HostName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) { $tcp.Close(); return @{ ok = $false; reason = 'TCP connect timeout' } }
        $tcp.EndConnect($iar)
        $ssl = [Net.Security.SslStream]::new($tcp.GetStream(), $false, ({ param($s,$c,$ch,$e) $null = $s,$c,$ch,$e; $true }))
        $ssl.AuthenticateAsClient($HostName)
        $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($ssl.RemoteCertificate)
        $exp = [datetime]$cert.NotAfter
        $daysLeft = [int]($exp - (Get-Date)).TotalDays
        $tcp.Close()
        @{ ok = $true; subject = $cert.Subject; issuer = $cert.Issuer; expiresOn = $exp.ToString('o'); daysLeft = $daysLeft }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

# ──────────────────────────── Internal probes (Windows-only) ────────────────────────────

function Test-WindowsService {
    param([Parameter(Mandatory)] [string] $Name)
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows host' } }
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        @{ ok = ($svc.Status -eq 'Running'); status = "$($svc.Status)"; displayName = $svc.DisplayName }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-NtpDrift {
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows host (w32tm)' } }
    try {
        $out = & w32tm /query /status 2>&1 | Out-String
        $ok = ($LASTEXITCODE -eq 0)
        @{ ok = $ok; raw = $out.Trim() }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-WinHttpProxy {
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows host (netsh)' } }
    try {
        $out = & netsh winhttp show proxy 2>&1 | Out-String
        @{ ok = ($LASTEXITCODE -eq 0); raw = $out.Trim() }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-CrlUrl {
    param([Parameter(Mandatory)] [string] $Url)
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows host (certutil)' } }
    try {
        $out = & certutil -url $Url 2>&1 | Out-String
        @{ ok = ($LASTEXITCODE -eq 0); raw = $out.Trim() }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-IisAppPools {
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows IIS host' } }
    try {
        Import-Module WebAdministration -ErrorAction Stop
        $pools = Get-ChildItem IIS:\AppPools | Select-Object Name, State
        $stopped = @($pools | Where-Object { $_.State -ne 'Started' })
        @{ ok = ($stopped.Count -eq 0); pools = $pools; stoppedCount = $stopped.Count }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

function Test-DiskSpace {
    param([string] $Drive = 'C')
    if (-not $IsWindows) { return @{ ok = $false; manual = $true; reason = 'Requires Windows host' } }
    try {
        $d = Get-PSDrive -Name $Drive -ErrorAction Stop
        $freeGb = [math]::Round($d.Free / 1GB, 1)
        $usedGb = [math]::Round($d.Used / 1GB, 1)
        @{ ok = ($freeGb -gt 10); freeGb = $freeGb; usedGb = $usedGb }
    } catch { @{ ok = $false; reason = $_.Exception.Message } }
}

# ──────────────────────────── Result helpers ────────────────────────────

function Add-MetadataFields {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id, [Parameter(Mandatory)] [System.Collections.Specialized.OrderedDictionary] $Entry)
    $md = Get-ProbeMetadata -Ctx $Ctx -Id $Id
    if (-not $md) { return }
    if ((Get-PropOrNull $md 'activity'))        { $Entry['activity']        = $md.activity }
    if ((Get-PropOrNull $md 'component'))       { $Entry['component']       = $md.component }
    if ((Get-PropOrNull $md 'category'))        { $Entry['category']        = $md.category }
    if ((Get-PropOrNull $md 'product'))         { $Entry['product']         = $md.product }
    if ((Get-PropOrNull $md 'platform'))        { $Entry['platform']        = $md.platform }
    if ((Get-PropOrNull $md 'desc'))            { $Entry['description']     = $md.desc }
    if ((Get-PropOrNull $md 'success'))         { $Entry['successCriteria'] = $md.success }
    if ((Get-PropOrNull $md 'path'))            { $Entry['referencePath']   = $md.path }
}

function Add-HealthResult {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [ValidateSet('Pass','Fail','N/A')] [string] $Status,
        [string] $Value,
        [string] $Notes,
        [hashtable] $Evidence
    )
    
    Write-Verbose2 -Ctx $Ctx -Message "PROBE RESULT [$Id]: $Status | $Value | $Notes"
    
    $entry = [ordered]@{ status = $Status }
    Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
    if ($Value)    { $entry.value    = $Value }
    if ($Notes)    { $entry.notes    = $Notes }
    if ($Evidence) { $entry.evidence = $Evidence }
    $Ctx.Results.healthChecks[$Id] = $entry
    $Ctx.Stats.run++
    switch ($Status) { 'Pass' { $Ctx.Stats.ok++ } 'Fail' { $Ctx.Stats.failed++ } 'N/A' { $Ctx.Stats.na++ } }
    if ($Ctx.Tui) {
        Switch-TuiCategoryForProbe -Ctx $Ctx -Id $Id
        $tuiStatus = switch ($Status) { 'Pass' {'pass'} 'Fail' {'fail'} default {'na'} }
        Write-TuiCheck -Tui $Ctx.Tui -Status $tuiStatus -Id $Id -Name (Get-ProbeName -Ctx $Ctx -Id $Id) -Value $Value -Reason $Notes
    }
}

function Add-FactResult {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Id,
        [string] $Value,
        [Parameter(Mandatory)] [ValidateSet('KEEP','FIX','RETIRE','MONITOR')] [string] $Action,
        [hashtable] $Evidence
    )
    
    Write-Verbose2 -Ctx $Ctx -Message "PROBE RESULT [$Id]: FACT ($Action) | $Value"
    
    $entry = [ordered]@{ value = $Value; action = $Action }
    Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
    if ($Evidence) { $entry.evidence = $Evidence }
    $Ctx.Results.deviceFacts[$Id] = $entry
    $Ctx.Stats.run++
    if ($Action -eq 'FIX' -or $Action -eq 'RETIRE') { $Ctx.Stats.failed++ } else { $Ctx.Stats.ok++ }
    if ($Ctx.Tui) {
        Switch-TuiCategoryForProbe -Ctx $Ctx -Id $Id
        $tuiStatus = if ($Action -in @('FIX','RETIRE')) { 'fail' } else { 'pass' }
        $display = if ($Action -ne 'KEEP') { "$Value  $Action" } else { $Value }
        Write-TuiCheck -Tui $Ctx.Tui -Status $tuiStatus -Id $Id -Name (Get-ProbeName -Ctx $Ctx -Id $Id) -Value $display
    }
}

function Add-Manual {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Reason,
        [string] $Stage = 'health'
    )
    $Ctx.ManualChecks.Add([pscustomobject]@{ id = $Id; reason = $Reason; stage = $Stage }) | Out-Null
    if ($Stage -eq 'health') {
        $entry = [ordered]@{ status = 'N/A' }
        Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
        $entry['notes'] = "Manual review required: $Reason"
        $Ctx.Results.healthChecks[$Id] = $entry
    } else {
        $entry = [ordered]@{ value = ''; action = 'KEEP' }
        Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
        $entry['notes'] = "Manual review required: $Reason"
        $Ctx.Results.deviceFacts[$Id] = $entry
    }
    $Ctx.Stats.manual++
    if ($Ctx.Tui) {
        Switch-TuiCategoryForProbe -Ctx $Ctx -Id $Id
        Write-TuiCheck -Tui $Ctx.Tui -Status 'manual' -Id $Id -Name (Get-ProbeName -Ctx $Ctx -Id $Id) -Value '' -Reason $Reason
    }
}

function Add-Skipped {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Reason,
        [string] $Stage = 'health'
    )
    $Ctx.SkippedChecks.Add([pscustomobject]@{ id = $Id; reason = $Reason; stage = $Stage }) | Out-Null
    if ($Stage -eq 'health') {
        $entry = [ordered]@{ status = 'N/A' }
        Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
        $entry['notes'] = "INFO: skipped — $Reason. Run manually."
        $Ctx.Results.healthChecks[$Id] = $entry
    } else {
        $entry = [ordered]@{ value = ''; action = 'KEEP' }
        Add-MetadataFields -Ctx $Ctx -Id $Id -Entry $entry
        $entry['notes'] = "INFO: skipped — $Reason. Run manually."
        $Ctx.Results.deviceFacts[$Id] = $entry
    }
    $Ctx.Stats.info++
    if ($Ctx.Tui) {
        Switch-TuiCategoryForProbe -Ctx $Ctx -Id $Id
        Write-TuiCheck -Tui $Ctx.Tui -Status 'skipped' -Id $Id -Name (Get-ProbeName -Ctx $Ctx -Id $Id) -Value '' -Reason $Reason
    }
}

function Add-Error {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Id, [Parameter(Mandatory)] [string] $Message)
    $Ctx.Errors.Add([pscustomobject]@{ id = $Id; message = $Message }) | Out-Null
    $Ctx.Stats.error++
    if ($Ctx.Tui) {
        Switch-TuiCategoryForProbe -Ctx $Ctx -Id $Id
        Write-TuiError -Tui $Ctx.Tui -Id $Id -Message $Message
    }
}

function Invoke-SafeProbe {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [scriptblock] $Body,
        [string] $Stage = 'health'
    )
    if ($Ctx.Tui) {
        Set-TuiCurrent -Tui $Ctx.Tui -Id $Id -Name (Get-ProbeName -Ctx $Ctx -Id $Id)
    }
    
    Write-Verbose2 -Ctx $Ctx -Message "START PROBE [$Id]"
    
    try { 
        & $Body 
    } catch {
        $msg = $_.Exception.Message
        
        Write-Verbose2 -Ctx $Ctx -Message "PROBE ERROR [$Id]: $msg"
        
        if ($msg -match '\b(404|405|406)\b') {
            $code = $Matches[1]
            Add-Skipped -Ctx $Ctx -Id $Id -Reason "API endpoint not available on this tenant (HTTP $code)" -Stage $Stage
            return
        }
        Add-Error -Ctx $Ctx -Id $Id -Message $msg
        if ($Stage -eq 'health') {
            $Ctx.Results.healthChecks[$Id] = [ordered]@{ status = 'N/A'; notes = "Probe error: $msg" }
        } else {
            $Ctx.Results.deviceFacts[$Id] = [ordered]@{ value = ''; action = 'KEEP'; notes = "Probe error: $msg" }
        }
    }
}

# ──────────────────────────── Output ────────────────────────────

function Get-DedupedStats {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx)

    $verdicts = @{}

    foreach ($id in $Ctx.Results.deviceFacts.Keys) {
        $action = $Ctx.Results.deviceFacts[$id].action
        $verdicts[$id] = switch ($action) {
            'FIX'     { 'failed' }
            'RETIRE'  { 'failed' }
            'MONITOR' { 'na' }
            default   { 'ok' }
        }
    }
    foreach ($id in $Ctx.Results.healthChecks.Keys) {
        $status = $Ctx.Results.healthChecks[$id].status
        $verdicts[$id] = switch ($status) {
            'Pass'  { 'ok' }
            'Fail'  { 'failed' }
            default { 'na' }
        }
    }
    foreach ($m in $Ctx.ManualChecks)  { $verdicts[$m.id] = 'manual' }
    foreach ($s in $Ctx.SkippedChecks) { $verdicts[$s.id] = 'info'   }
    foreach ($e in $Ctx.Errors)        { $verdicts[$e.id] = 'error'  }

    $stats = [ordered]@{ ok = 0; failed = 0; na = 0; manual = 0; info = 0; error = 0; run = 0 }
    foreach ($v in $verdicts.Values) { $stats[$v]++ }
    $stats.run = ($stats.ok + $stats.failed + $stats.na + $stats.manual + $stats.info + $stats.error)
    return $stats
}

function Write-ProbeOutput {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Path)

    $payload = [ordered]@{
        schemaVersion     = '1.0.0'
        generatedAt       = (Get-Date).ToUniversalTime().ToString('o')
        runner            = [ordered]@{
            host       = [Environment]::MachineName
            user       = [Environment]::UserName
            os         = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'macOS' } elseif ($IsLinux) { 'Linux' } else { 'Unknown' }
            psVersion  = $PSVersionTable.PSVersion.ToString()
        }
        tenant            = $Ctx.Config.tenant
        organizationGroup = if ($Ctx.Org) { [ordered]@{
            name    = $Ctx.Org.Name
            groupId = $Ctx.Org.GroupId
            id      = $Ctx.Org.Id
            uuid    = $Ctx.Org.Uuid
        } } else { $null }
        stats             = (Get-DedupedStats -Ctx $Ctx)
        rawBlueprintData  = if ($Ctx.Metadata.ContainsKey('RawBlueprintData')) { $Ctx.Metadata['RawBlueprintData'] } else { $null }
        # Purely structural/informational — see OrgTopology.ps1. Absent (not
        # merely empty) when collection is disabled or fails, so it never
        # implies a health verdict the way healthChecks/deviceFacts do.
        organizationGroupTree = $Ctx.OrgTopology
        healthChecks      = $Ctx.Results.healthChecks
        deviceFacts       = $Ctx.Results.deviceFacts
        manualChecks      = $Ctx.ManualChecks
        skippedChecks     = $Ctx.SkippedChecks
        errors            = $Ctx.Errors
    }
    $json = $payload | ConvertTo-Json -Depth 12
    $json | Set-Content -Path $Path -Encoding UTF8
}