Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

# Helpers for Compare-WS1Environments.ps1: work out what each -Environment
# entry is, redact what goes into the page, and pack every environment's snapshot into the HTML template.
# All comparison happens in the page itself (lib/report-template.html).

$script:Redacted = '[REDACTED]'

# Same field-name rule the blueprint-engine UEM Resources browser uses
# (frontend/lib/blueprint/brownfield/uem-resources-raw.ts): only *string*
# values under these names are secrets. Numeric and boolean password *policy*
# fields (MinimumPasswordLength, AllowPasswordChange) are configuration and stay.
$script:SecretKeyPattern = 'passphrase|password|secret|privatekey|private_key|sharedkey|shared_key|psk|apikey|api_key|accesstoken|access_token|refreshtoken|refresh_token|clientsecret|client_secret|\bpfx\b|\bp12\b|pkcs12'
# Long unbroken base64/hex runs: certificate and key blobs.
$script:EncodedBlobPattern = '^[A-Za-z0-9+/=]{256,}$'
$script:EmailPattern = '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+'
# User attributes the Access probes sample into healthChecks/deviceFacts
# evidence (e.g. V013's sample user). Only applied inside evidence, since the
# same names (displayName, name) are ordinary configuration elsewhere.
$script:PersonalKeyPattern = '^(user_?name|first_?name|last_?name|given_?name|family_?name|display_?name|name|email|emails|mail|upn|user_?principal_?name|phone.*|mobile.*|employee_?id|external_?id|distinguished_?name)$'

function Write-CompareInfo {
    param([string] $Message, [switch] $Quiet)
    if (-not $Quiet) { Write-Host $Message -ForegroundColor Cyan }
}

function Write-CompareWarning {
    param([string] $Message)
    Write-Host "WARNING: $Message" -ForegroundColor Yellow
}

function Read-JsonDocument {
    param([Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "File not found: $Path" }
    try {
        return Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable -Depth 100
    } catch {
        throw "Could not read '$Path' as JSON: $($_.Exception.Message)"
    }
}

function Resolve-EnvironmentSpec {
    param([Parameter(Mandatory)] [string[]] $Environment)

    # `pwsh -File script.ps1 -Environment a,b` (from bash or cmd) delivers the
    # list as one comma-joined string rather than an array, so split it again
    # unless the whole string is itself an existing path.
    $entries = foreach ($e in $Environment) {
        $bare = if ($e -match '^[^=\\/]+=(.+)$') { $Matches[1] } else { $e }
        if ($e.Contains(',') -and -not (Test-Path -LiteralPath $bare)) {
            $e.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        } else { $e }
    }

    foreach ($entry in $entries) {
        $label = $null
        $path = $entry
        # 'Label=path'. The label may not contain a path separator, so a path
        # that merely contains '=' further along is left alone.
        if ($entry -match '^([^=\\/]+)=(.+)$') {
            $label = $Matches[1].Trim()
            $path = $Matches[2].Trim()
        }
        $doc = Read-JsonDocument -Path $path
        $kind =
            if ($doc.ContainsKey('healthChecks') -or $doc.ContainsKey('rawBlueprintData') -or $doc.ContainsKey('organizationGroupTree')) { 'output' }
            elseif ($doc.ContainsKey('auth')) { 'config' }
            else { throw "'$path' is neither a config (has auth) nor a configuration snapshot (has rawBlueprintData)." }

        [pscustomobject]@{
            Label      = $label
            Path       = $path
            Kind       = $kind
            OutputFile = $null
        }
    }
}

function ConvertTo-SafeFileName {
    param([string] $Value)
    $safe = ($Value -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    if (-not $safe) { $safe = 'environment' }
    return $safe
}

function Read-ProbeOutput {
    param([Parameter(Mandatory)] [string] $Path)
    $doc = Read-JsonDocument -Path $Path
    if (-not ($doc.ContainsKey('healthChecks') -or $doc.ContainsKey('rawBlueprintData') -or $doc.ContainsKey('organizationGroupTree'))) {
        throw "'$Path' is not a configuration snapshot or WS1 Brownfield Probe output."
    }
    return $doc
}

function Resolve-EnvironmentLabels {
    param([Parameter(Mandatory)] [object[]] $Environments)

    $seen = @{}
    foreach ($e in $Environments) {
        $label = $e.Spec.Label
        if (-not $label) {
            $og = $e.Doc['organizationGroup']
            $label =
                if ($og -and $og['name']) { [string]$og['name'] }
                elseif ($og -and $og['groupId']) { [string]$og['groupId'] }
                else { [IO.Path]::GetFileNameWithoutExtension($e.Spec.OutputFile) }
        }
        $unique = $label
        $n = 2
        while ($seen.ContainsKey($unique)) { $unique = "$label ($n)"; $n++ }
        $seen[$unique] = $true
        $e.Spec.Label = $unique
    }
}

function Protect-ProbeValue {
    param($Value, [string] $Key, [bool] $InEvidence, [bool] $KeepPersonalData)

    if ($null -eq $Value) { return $null }

    if ($Value -is [System.Collections.IDictionary]) {
        $out = [ordered]@{}
        foreach ($k in @($Value.Keys)) {
            $childInEvidence = $InEvidence -or ($k -eq 'evidence')
            $out[$k] = Protect-ProbeValue -Value $Value[$k] -Key ([string]$k) -InEvidence $childInEvidence -KeepPersonalData $KeepPersonalData
        }
        return $out
    }

    if ($Value -is [System.Collections.IList]) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $list.Add((Protect-ProbeValue -Value $item -Key $Key -InEvidence $InEvidence -KeepPersonalData $KeepPersonalData))
        }
        return , $list.ToArray()
    }

    if ($Value -is [string]) {
        if ($Value -eq '') { return $Value }
        if ($Key -match $script:SecretKeyPattern) { return $script:Redacted }
        if ($Value -match $script:EncodedBlobPattern) { return "$($script:Redacted) ($($Value.Length) characters of encoded data)" }
        if (-not $KeepPersonalData) {
            if ($InEvidence -and $Key -match $script:PersonalKeyPattern) { return $script:Redacted }
            return ($Value -replace $script:EmailPattern, $script:Redacted)
        }
    }
    return $Value
}

# Only the configuration parts of a snapshot or probe output go into the page.
# A full probe output also carries health checks and device facts; those are
# dropped here, along with errors and skips that aren't from config extraction.
function Select-ConfigSections {
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $Doc)
    $isExtract = { param($row) $row -is [System.Collections.IDictionary] -and ([string]$row['id']).StartsWith('Extract-') }
    $out = [ordered]@{}
    foreach ($k in 'schemaVersion', 'kind', 'generatedAt', 'runner', 'tenant', 'organizationGroup', 'uemVersion', 'rawBlueprintData', 'organizationGroupTree') {
        if ($Doc.Contains($k)) { $out[$k] = $Doc[$k] }
    }
    foreach ($k in 'errors', 'skippedChecks') {
        $out[$k] = @(@($Doc[$k]) | Where-Object { & $isExtract $_ })
    }
    return $out
}

function Protect-ProbeDocument {
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $Doc, [bool] $KeepPersonalData)
    $safe = Protect-ProbeValue -Value $Doc -Key '' -InEvidence $false -KeepPersonalData $KeepPersonalData
    if (-not $KeepPersonalData -and $safe['runner'] -is [System.Collections.IDictionary]) {
        $safe['runner'].Remove('user')
    }
    return $safe
}

function New-ComparisonReport {
    param(
        [Parameter(Mandatory)] [object[]] $Environments,
        [Parameter(Mandatory)] [string] $Title,
        [Parameter(Mandatory)] [string] $TemplatePath,
        [switch] $KeepPersonalData
    )

    Resolve-EnvironmentLabels -Environments $Environments

    $envs = foreach ($e in $Environments) {
        [ordered]@{
            label    = $e.Spec.Label
            source   = if ($e.Spec.Kind -eq 'config') { 'collected' } else { 'file' }
            fileName = [IO.Path]::GetFileName($e.Spec.OutputFile)
            probe    = Protect-ProbeDocument -Doc (Select-ConfigSections -Doc $e.Doc) -KeepPersonalData ([bool]$KeepPersonalData)
        }
    }

    $payload = [ordered]@{
        title                = $Title
        generatedAt          = (Get-Date).ToUniversalTime().ToString('o')
        tool                 = 'ws1-env-compare 1.0.0'
        personalDataRedacted = -not $KeepPersonalData
        environments         = @($envs)
    }

    # '</' is escaped so no string value can close the <script> block the
    # data sits in; '<\/' is still the same string once parsed as JSON.
    $json = ($payload | ConvertTo-Json -Depth 100 -Compress).Replace('</', '<\/')

    $template = Get-Content -Raw -LiteralPath $TemplatePath
    if (-not $template.Contains('/*__REPORT_DATA__*/null')) { throw "Report template is missing its data placeholder: $TemplatePath" }
    return $template.
        Replace('__REPORT_TITLE__', [System.Net.WebUtility]::HtmlEncode($Title)).
        Replace('/*__REPORT_DATA__*/null', $json)
}
