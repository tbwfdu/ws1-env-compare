#requires -Version 7.0
<#
WS1 Environment Compare: collects the configuration of two or more
Workspace ONE UEM environments (or reuses snapshot / probe output files you
already have) and writes a single self-contained HTML page showing where
their configuration differs.

USAGE:
  # Collect each environment, then compare (labels are optional: Label=path)
  pwsh ./Compare-WS1Environments.ps1 -Environment 'Prod=./prod.config.json','UAT=./uat.config.json'

  # Compare snapshots you already have (no tenant calls at all)
  pwsh ./Compare-WS1Environments.ps1 -Environment 'Prod=./prod.snapshot.json','UAT=./uat.snapshot.json'

  # Mix both and name the report
  pwsh ./Compare-WS1Environments.ps1 -Environment './prod.config.json','./uat.snapshot.json' -OutputPath ./compare.html

Each -Environment entry is detected by content: a config (has `auth`) is
collected first; a snapshot or WS1 Brownfield Probe output (has
`rawBlueprintData` or `organizationGroupTree`) is used as-is. Collection is
read-only: it only reads configuration through the UEM REST API.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [Alias('Path')]
    [string[]] $Environment,

    [string] $OutputPath,

    # Where the configuration snapshot for each collected environment is saved.
    [string] $WorkDir,

    [string] $Title = 'Workspace ONE UEM Configuration Comparison',

    # Keep email addresses and user attributes instead of redacting them.
    [switch] $KeepPersonalData,

    # Accept the Omnissa Flings License Agreement without the YES/NO prompt
    # (for unattended runs). The agreement is still printed.
    [switch] $AcceptEula,

    [switch] $Quiet
)

Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/CompareReport.ps1')
. (Join-Path $PSScriptRoot 'lib/CollectConfig.ps1')

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
if (-not $OutputPath) { $OutputPath = "./ws1-env-compare-$stamp.html" }
if (-not $WorkDir)    { $WorkDir    = "./ws1-env-compare-runs/$stamp" }

# The tool is built on the WS1 Brownfield Probe, an Omnissa Fling, so its
# license is shown and must be accepted on every run, before anything else.
if (-not (Confirm-CompareEula -AcceptEula:$AcceptEula)) { exit 1 }

$specs = @(Resolve-EnvironmentSpec -Environment $Environment)
if ($specs.Count -lt 2) { throw 'Give at least two environments to compare.' }

$loaded = [System.Collections.Generic.List[object]]::new()

foreach ($spec in $specs) {
    if ($spec.Kind -eq 'config') {
        $name = if ($spec.Label) { $spec.Label } else { [IO.Path]::GetFileNameWithoutExtension($spec.Path) }
        Write-CompareInfo "Collecting '$name' from $($spec.Path)" -Quiet:$Quiet
        $outFile = Join-Path $WorkDir ("{0}.snapshot.json" -f (ConvertTo-SafeFileName $name))
        try {
            $spec.OutputFile = Invoke-ConfigCollection -ConfigPath $spec.Path -OutputPath $outFile -Label $name -Quiet:$Quiet
        } catch {
            Write-Host "ERROR: could not collect '$name': $($_.Exception.Message)" -ForegroundColor Red
            continue
        }
    } else {
        $spec.OutputFile = $spec.Path
    }
    $doc = Read-ProbeOutput -Path $spec.OutputFile
    $loaded.Add([pscustomobject]@{ Spec = $spec; Doc = $doc })
}

if ($loaded.Count -lt 2) { throw 'Fewer than two environments were collected; nothing to compare. See the errors above.' }

$html = New-ComparisonReport -Environments $loaded -Title $Title `
    -TemplatePath (Join-Path $PSScriptRoot 'lib/report-template.html') `
    -KeepPersonalData:$KeepPersonalData

$outDir = Split-Path -Parent $OutputPath
if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
Set-Content -Path $OutputPath -Value $html -Encoding UTF8 -NoNewline

$resolved = (Resolve-Path $OutputPath).Path
Write-CompareInfo "Comparison report written to $resolved" -Quiet:$Quiet
if (-not $KeepPersonalData) {
    Write-CompareInfo 'Email addresses, user attributes and secrets were redacted. Pass -KeepPersonalData to keep personal data.' -Quiet:$Quiet
}
exit 0
