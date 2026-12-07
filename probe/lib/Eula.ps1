Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

# Omnissa Flings License Agreement gate. The probe is distributed as a Fling,
# so the person running it has to read and accept the agreement before it
# does anything else (no module installs, no tenant calls). The full text
# ships next to the script as OMNISSA_FLINGS_LICENSE.txt rather than being
# fetched at run time, so the gate works offline and shows exactly the text
# being agreed to. Acceptance is remembered per OS user and per agreement
# text: if the file changes (a new agreement version), the gate prompts again.

$script:EULA_TITLE      = 'Omnissa Flings License Agreement'
$script:EULA_VERSION    = '2026.0001'
$script:EULA_SOURCE_URL = 'https://www.omnissa.com/omnissa-flings-license-agreement/'

function Get-EulaStatePath {
    $root = [Environment]::GetFolderPath('ApplicationData')
    if (-not $root) { $root = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' } }
    Join-Path $root 'ws1-probe' 'eula-acceptance.json'
}

function Get-EulaTextHash {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Text)
    # Normalise line endings first so a git autocrlf checkout on Windows
    # hashes the same as the committed LF file and doesn't re-prompt.
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Text -replace "`r`n", "`n"))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) }
    finally { $sha.Dispose() }
}

function Test-EulaAccepted {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string] $Hash
    )
    if (-not (Test-Path -LiteralPath $StatePath)) { return $false }
    try {
        $record = Get-Content -Raw -LiteralPath $StatePath | ConvertFrom-Json
    } catch {
        return $false
    }
    ($record.sha256 -eq $Hash) -and ($record.version -eq $script:EULA_VERSION)
}

function Save-EulaAcceptance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string] $Hash,
        [Parameter(Mandatory)] [ValidateSet('interactive', 'switch')] [string] $Method
    )
    # A failed write only costs a re-prompt next run, so it warns rather
    # than blocking a run the user has just accepted.
    try {
        $dir = Split-Path -Parent $StatePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [ordered]@{
            agreement     = $script:EULA_TITLE
            version       = $script:EULA_VERSION
            sha256        = $Hash
            acceptedAtUtc = [DateTime]::UtcNow.ToString('o')
            method        = $Method
        } | ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding utf8
        $true
    } catch {
        Write-Warning "Could not record license acceptance at ${StatePath}: $($_.Exception.Message). You will be asked again next run."
        $false
    }
}

function Format-EulaLines {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text,
        [int] $Width = 80
    )
    # The license file stores one paragraph per line; wrap each to the
    # terminal width on word boundaries, hard-breaking only words (URLs)
    # longer than a whole line.
    if ($Width -lt 20) { $Width = 20 }
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($para in ($Text -replace "`r`n", "`n").TrimEnd("`n").Split("`n")) {
        if ($para.Trim() -eq '') { $out.Add(''); continue }
        $line = ''
        foreach ($word in ($para.Trim() -split ' +')) {
            while ($word.Length -gt $Width) {
                if ($line) { $out.Add($line); $line = '' }
                $out.Add($word.Substring(0, $Width))
                $word = $word.Substring($Width)
            }
            if (-not $word) { continue }
            if (-not $line) { $line = $word }
            elseif ($line.Length + 1 + $word.Length -le $Width) { $line += ' ' + $word }
            else { $out.Add($line); $line = $word }
        }
        if ($line) { $out.Add($line) }
    }
    , $out.ToArray()
}

function Get-EulaConsoleSize {
    $w = 80; $h = 24
    try {
        if ([Console]::WindowWidth -gt 0)  { $w = [Console]::WindowWidth }
        if ([Console]::WindowHeight -gt 0) { $h = [Console]::WindowHeight }
    } catch { }
    @{ Width = $w; Height = $h }
}

function Write-EulaIntro {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $LicensePath,
        [switch] $UseSpectre
    )
    $intro = 'The WS1 Brownfield Probe is an Omnissa Fling. Before it runs, read the license agreement below and accept it. Your tenant has not been contacted yet.'
    if ($UseSpectre) {
        $body = @(
            (Get-SpectreEscapedText $intro)
            ''
            "[grey]A copy is saved next to the probe:[/] $(Get-SpectreEscapedText $LicensePath)"
            "[grey]It is also published at:[/] $(Get-SpectreEscapedText $script:EULA_SOURCE_URL)"
        ) -join "`n"
        Write-SpectreHost ''
        Format-SpectrePanel -Header "[bold]$($script:EULA_TITLE)[/] [grey]v$($script:EULA_VERSION)[/]" `
                            -Data $body -Color Cyan1 -Border Rounded -Expand | Out-SpectreHost | Out-Host
        Write-SpectreHost ''
        return
    }
    $rule = '=' * 60
    Write-Host ''
    Write-Host $rule -ForegroundColor Cyan
    Write-Host "  $($script:EULA_TITLE)  (v$($script:EULA_VERSION))" -ForegroundColor Cyan
    Write-Host $rule -ForegroundColor Cyan
    Write-Host $intro
    Write-Host "A copy is saved next to the probe: $LicensePath" -ForegroundColor DarkGray
    Write-Host "It is also published at: $($script:EULA_SOURCE_URL)" -ForegroundColor DarkGray
    Write-Host ''
}

function Show-EulaText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $Lines,
        [int] $PageSize = 20,
        [switch] $UseSpectre
    )
    if ($PageSize -lt 5) { $PageSize = 5 }
    $pageCount = [Math]::Max(1, [int][Math]::Ceiling($Lines.Count / $PageSize))
    $page = 1
    $i = 0
    while ($i -lt $Lines.Count) {
        # "Show the rest" renders everything left as one final page.
        $end  = if ($page -le $pageCount) { [Math]::Min($i + $PageSize, $Lines.Count) - 1 } else { $Lines.Count - 1 }
        $last = $end -ge $Lines.Count - 1
        $chunk = $Lines[$i..$end]
        $label = if ($last) { 'end of agreement' } else { "page $page of $pageCount" }
        if ($UseSpectre) {
            # Get-SpectreEscapedText rejects '', and blank lines separate paragraphs.
            $body = ($chunk | ForEach-Object { if ($_) { Get-SpectreEscapedText $_ } else { '' } }) -join "`n"
            Format-SpectrePanel -Header "[grey]$($script:EULA_TITLE) · $label[/]" `
                                -Data $body -Color Grey50 -Border Rounded -Expand | Out-SpectreHost | Out-Host
        } else {
            Write-Host "--- $($script:EULA_TITLE), $label ---" -ForegroundColor DarkGray
            $chunk | ForEach-Object { Write-Host $_ }
        }
        $i = $end + 1
        if ($last) { break }
        $resp = Read-Host "Page $page of $pageCount. Enter: next page, A: show the rest"
        $page = if ("$resp".Trim() -match '^(?i)a') { $pageCount + 1 } else { $page + 1 }
    }
}

function Clear-EulaKeyBuffer {
    # Drops keys typed ahead while paging (e.g. Enter pressed a few more
    # times than there were pages), so they can't answer the accept prompt.
    try {
        while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    } catch { }
}

function Read-EulaDecision {
    <#
    Asks until it gets an explicit YES or NO. A blank or unrecognised answer
    asks again rather than counting as a decline, so a stray Enter at the end
    of the agreement doesn't exit the probe.
    #>
    [CmdletBinding()]
    param([switch] $UseSpectre)
    $question = "Do you accept the terms of the $($script:EULA_TITLE)?"
    if ($UseSpectre) { Write-SpectreHost "[bold]$question[/]" }
    else             { Write-Host $question -ForegroundColor Cyan }
    while ($true) {
        $answer = "$(Read-Host 'Type YES to accept or NO to decline')".Trim()
        if ($answer -ieq 'yes') { return $true }
        if ($answer -ieq 'no')  { return $false }
        if ($UseSpectre) { Write-SpectreHost '[yellow]Please type YES or NO.[/]' }
        else             { Write-Host 'Please type YES or NO.' -ForegroundColor Yellow }
    }
}

function Confirm-EulaAcceptance {
    <#
    Returns $true when the agreement is (or already was) accepted, $false
    when the user declines. Throws when acceptance is required but cannot be
    asked for (stdin redirected and no -AcceptEula), or when the license file
    is missing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $LicensePath,
        [string] $StatePath = (Get-EulaStatePath),
        [switch] $AcceptEula,
        [switch] $NonInteractive,
        [switch] $Quiet,
        [switch] $UseSpectre,
        [int] $Width = 0,
        [int] $PageSize = 0
    )
    if (-not (Test-Path -LiteralPath $LicensePath)) {
        throw "License file not found: $LicensePath. The probe must ship with the $($script:EULA_TITLE); restore OMNISSA_FLINGS_LICENSE.txt from the original download."
    }
    $text = Get-Content -Raw -LiteralPath $LicensePath -Encoding utf8
    $hash = Get-EulaTextHash -Text $text

    if (Test-EulaAccepted -StatePath $StatePath -Hash $hash) { return $true }

    if ($AcceptEula) {
        if (-not $Quiet) {
            Write-Host "$($script:EULA_TITLE) (v$($script:EULA_VERSION)) accepted via -AcceptEula. Full text: $LicensePath" -ForegroundColor DarkGray
        }
        Save-EulaAcceptance -StatePath $StatePath -Hash $hash -Method 'switch' | Out-Null
        return $true
    }

    if ($NonInteractive) {
        throw "The $($script:EULA_TITLE) (v$($script:EULA_VERSION)) has not been accepted, and it cannot be shown because input is redirected. Read $LicensePath, then re-run with -AcceptEula to accept it."
    }

    # Spectre panels take 4 columns (2 borders + 2 padding) and 2 rows
    # (top + bottom border); leave room for the page prompt as well.
    $size = Get-EulaConsoleSize
    $chrome = if ($UseSpectre) { @{ W = 6; H = 5 } } else { @{ W = 2; H = 3 } }
    if ($Width -le 0)    { $Width = [Math]::Min($size.Width - $chrome.W, 100) }
    if ($PageSize -le 0) { $PageSize = $size.Height - $chrome.H }

    # The agreement uses typographic quotes; make sure they render rather
    # than turning into '?' on a console that isn't already UTF-8. Spectre
    # mode is left alone: swapping the encoding replaces Console.Out under
    # Spectre's own writer.
    $prevEncoding = $null
    if (-not $UseSpectre) {
        try { $prevEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.UTF8Encoding]::new() } catch { }
    }
    try {
        Write-EulaIntro -LicensePath $LicensePath -UseSpectre:$UseSpectre
        Show-EulaText -Lines (Format-EulaLines -Text $text -Width $Width) -PageSize $PageSize -UseSpectre:$UseSpectre
        Clear-EulaKeyBuffer
        $accepted = Read-EulaDecision -UseSpectre:$UseSpectre
    } finally {
        if ($prevEncoding) { try { [Console]::OutputEncoding = $prevEncoding } catch { } }
    }

    if ($accepted) {
        Save-EulaAcceptance -StatePath $StatePath -Hash $hash -Method 'interactive' | Out-Null
        if ($UseSpectre) { Write-SpectreHost '[green]License accepted.[/]'; Write-SpectreHost '' }
        else             { Write-Host 'License accepted.' -ForegroundColor Green; Write-Host '' }
        return $true
    }
    $msg = 'License not accepted. The probe has not run and has not contacted your tenant.'
    if ($UseSpectre) { Write-SpectreHost "[yellow]$msg[/]" } else { Write-Host $msg -ForegroundColor Yellow }
    $false
}
