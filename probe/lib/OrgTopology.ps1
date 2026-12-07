Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

<#
Org Group hierarchy + per-OG resource inventory — purely structural/informational
data (no pass/fail, no health-check semantics). Populates $Ctx.OrgTopology, which
Write-ProbeOutput (Common.ps1) serializes as the top-level `organizationGroupTree`
field. Absent entirely if collection fails or is disabled — this feature never
contributes to healthChecks / deviceFacts / stats.

VERIFICATION STATUS (2026-07-23): the /children endpoint and its response shape
(bare JSON array, version=1 header, nested ParentLocationGroup.Id.Value parent
pointer) are CONFIRMED against a live SaaS tenant. Scripts and FreestyleWorkflows
shapes also match ones already observed to return real data against a live SaaS
tenant in a related probe variant. The ownership filter (Test-OwnedByOg), the
Sensors endpoint, and the Apps endpoint are ported from a sibling project
(superposition-private's lib/ws1-categories.ts / lib/ws1-population.ts) that
already runs the same filter against live WS1 tenants in production. Per-OG
platform device counts mirror that same project's countDevicesByOs.

STATUS UPDATE (2026-07-24), per category, after a live-tenant pass via
Wingman + the Omnissa UEM API reference:
  - DeviceProfiles, CompliancePolicies: CONFIRMED (endpoint, key, and the
    version=1-only requirement all verified against dbl-uat).
  - DropShipProvisioning, Peripherals, VppOrders, WorkspaceOneContent: the
    ENDPOINT PATH is now confirmed correct against the API reference (the
    previous paths for all four never existed at all -- e.g. dropship-
    provisioning actually lives under /api/system/groups/{uuid}/, not
    /API/mdm/dropship/...). The exact response wrapper key for each is still
    an informed guess -- no reference implementation exists to check against,
    unlike Scripts/Sensors/Profiles/SmartGroups/Apps -- so a 0 count from
    these four could still mean "wrong key" rather than "genuinely empty."
  - Baselines, DeviceUpdateDeployments, Staging, Certificates, Books: NO
    matching per-OG list/search endpoint surfaced in the API reference at
    all. Baselines' two Wingman tools (uem_get_baseline_templates /
    uem_search_baseline_policies) are the vendor TEMPLATE catalog (Microsoft/
    CIS), a different concept from baselines actually assigned at an OG.
    Device Update Deployments appears to require listing "Updates" first,
    then querying deployments per-update-UUID -- there's no blanket per-OG
    deployments list. Books turned out to be a `type` filter on the same
    /api/mam/apps/search endpoint Applications already uses, not a separate
    endpoint -- unresolved here since the exact filter value isn't confirmed.
    These five categories' path lists remain what they were before: a
    starting point, not a contract — same caveat Common.ps1 already carries
    for Invoke-Ws1Access's media types. Now-visible `error` fields (see
    below) mean a wrong guess here shows up honestly as a failure rather than
    a silent 0.

STATUS UPDATE (2026-07-27): every resource item now carries an optional
`platform` field (windows/apple/android, matching stats.platforms' own
vocabulary), not just {name, id}. Three different confidence tiers, all
labeled at their own call site rather than presented as uniformly certain:
  - Applications: CERTAIN, no guessing involved -- Get-OrgGroupApps already
    fetches WinRT and AppleOsX as two separate calls, so which platform an
    app came from is known from the fetch itself, not the row's own fields.
  - VppOrders, Books, DropShipProvisioning: ASSUMED, not read from any field
    at all -- Volume Purchase Program, eBooks, and Apple Business/School
    Manager dropship provisioning are each an Apple-exclusive WS1 feature by
    product design (there is no Windows/Android equivalent), so every item
    in these three categories is forced to 'apple' via ModernResourceCategory/
    ResourceCategory's new -ForcePlatform param. This is a product-level fact
    (true regardless of tenant), not a live-tenant-confirmed field read --
    flagged here as exactly that kind of assumption.
  - Every other category: BEST EFFORT via ConvertTo-ResourceItemSummary's
    Platform/PlatformType/platform/platform_type/DeviceType candidate list.

STATUS UPDATE (2026-07-27, continued): the categories in that "best effort"
tier are no longer uniformly unverified -- a live Wingman pass against
dbl-uat (OG 1418) confirmed real per-row shapes for three of them, each
already matched by the existing candidate list without any code change:
  - DeviceProfiles: CONFIRMED. /API/mdm/profiles/search rows carry a
    PascalCase `Platform` field, e.g. `"Platform": "AppleOsX"` -- matches
    this file's own probe path/key choices exactly.
  - Scripts, Sensors: CONFIRMED. Both carry a lowercase `platform` field
    using WS1's OTHER casing convention, e.g. `"platform": "WIN_RT"` /
    `"platform": "APPLE_OSX"` (upper-snake-case values, not PascalCase) --
    Get-PropOrNull's property lookup and PowerShell's own case-insensitive
    member access mean the candidate list's `'Platform'` entry matches this
    lowercase field fine as-is; ConvertTo-ResourcePlatformKey's substring
    match (not exact-value) handles the different casing convention the
    same way it already handles Profiles' PascalCase values.
  - SmartGroups: CONFIRMED ABSENT, not just unverified -- real SmartGroups
    rows (e.g. `/API/mdm/smartgroups/search`) carry no platform-ish field of
    any kind. Not a gap: a WS1 Smart Group's criteria can legitimately span
    multiple platforms, so there was never a single scalar value to read
    here in the first place. `platform: null` for every Smart Group item is
    the correct, permanent outcome, not a pending TODO.
  - Applications: the raw row (from the same Wingman pass) also carries a
    numeric `Platform` enum (10 seen for AppleOsX rows, 12 for WinRT rows,
    confirmed by comparing a platform-filtered vs. unfiltered search) --
    deliberately still NOT read here. Get-OrgGroupApps' own per-platform
    fetch loop already gives a fully reliable string constant for free;
    decoding an undocumented numeric enum (whose Android/other values are
    unknown) would only add a second, less reliable path to the same
    answer.
  - CompliancePolicies: platform-SCOPED BY DESIGN per Omnissa's own product
    docs ("Select a platform from the Add Compliance Policy page on which
    to base your compliance policy" -- UEM Managing Devices guide), but
    still NOT independently verified at the JSON-field level: dbl-uat has
    zero compliance policies configured, so there was no live row to
    inspect, and the API help text for CompliancePolicyV1_Search doesn't
    expose a response schema either. Stays in the best-effort tier.
  - Baselines/FreestyleWorkflows/DeviceUpdateDeployments/Staging/
    Certificates/Peripherals/DropShipProvisioning/Books/WorkspaceOneContent:
    unchanged -- Wingman has no search tool for any of these categories, so
    they remain whatever this file's existing per-endpoint confidence note
    already says (several aren't even confirmed to have a real endpoint at
    all, see the 2026-07-24 status update above).

CORRECTION (2026-07-24): this file previously claimed Users/Admins/Devices
per-OG totals "come directly off the already-fetched /children record, no
extra call" as CONFIRMED. A real probe run against a live tenant the same day
showed every single node's Users/Admins/Devices came back $null -- that
tenant's /children response simply doesn't carry those fields, contradicting
the earlier claim. New-TreeNode now tries the /children record first (still
free when present) and falls back to dedicated per-OG calls otherwise:
Get-OrgGroupUserCount (CONFIRMED, ported from superposition-private's
countUsers -- /api/system/users/search, pinned to Accept version=1 because
that reference notes v2 500s on at least one real tenant),
Get-OrgGroupDeviceCount (CONFIRMED, same endpoint family as
Get-OrgGroupPlatformCounts), and Get-OrgGroupAdminCount (endpoint's existence
confirmed via the UEM OpenAPI spec, but its response shape is an informed
guess -- no reference implementation exists to port, since
superposition-private only tracks Users/Devices, never Admins). The same
real run also showed every resource category returning a literal 0 for a root
OG that a sibling code path (ExtractBlueprint.ps1's rawBlueprintData) proved
had real Scripts data -- Get-UemPaginatedData/Get-UemModernFeatureData/
Get-OrgGroupApps/Get-OrgGroupSmartGroups now all surface a request failure as
an `error` string on the category (see their doc comments) instead of
silently collapsing it to the same shape as a genuine zero, so a future run
against a misbehaving endpoint is diagnosable instead of a silent black box.
Get-RowOwnerOgId/Get-RowOwnerOgUuid also gained the snake_case field-name
variants (organization_group_id/_uuid) that superposition-private's ownedByOg
already checks -- a live Scripts row from that same run carries only
`organization_group_uuid`, which the old candidate list never matched.
#>

# ──────────────────────────── Child-OG discovery ──────────────────────────

# GET /API/system/groups/{id}/children — returns the OG plus ALL descendants
# (flattened), not one level down. CONFIRMED against a live tenant (2026-07-23,
# version=1 header): the payload is a bare JSON array, not wrapped in an object
# -- OrganizationGroups/LocationGroups/Children never match, so those are kept
# only as a fallback for a UEM version/config that does wrap it.
function Get-ChildOrganizationGroups {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $ParentId
    )
    try {
        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/system/groups/$ParentId/children" -Accept 'application/json;version=1'
    } catch {
        return @{ ok = $false; items = @(); reason = $_.Exception.Message }
    }
    if ($null -eq $r) { return @{ ok = $true; items = @() } }
    $items = Get-PropOrNull $r 'OrganizationGroups'
    if ($null -eq $items) { $items = Get-PropOrNull $r 'LocationGroups' }
    if ($null -eq $items) { $items = Get-PropOrNull $r 'Children' }
    if ($null -eq $items) { $items = $r }
    @{ ok = $true; items = @($items) }
}

# Extracts {Name, GroupId, Id, Uuid, ParentId} from a raw OG object returned by
# search/children endpoints. Id-unwrap mirrors Resolve-OrganizationGroup's logic
# in Common.ps1 (kept as a local copy rather than a shared refactor, so this
# module has no risk of destabilizing that already-relied-upon function).
# Parent pointer CONFIRMED against a live tenant (2026-07-23): it's a nested
# `ParentLocationGroup: { Id: { Value }, Uuid }` object, not a flat
# ParentId-style field -- the flat-field guesses are kept only as a fallback.
function ConvertTo-OrgGroupNode {
    param([Parameter(Mandatory)] $Raw)

    $idRaw = Get-PropOrNull $Raw 'Id'
    $idValue =
        if ($null -ne $idRaw -and $idRaw -is [pscustomobject]) {
            $v = Get-PropOrNull $idRaw 'Value'
            if ($null -ne $v) { [int]$v } else { 0 }
        }
        elseif ($null -ne (Get-PropOrNull $Raw 'LocationGroupId')) {
            [int](Get-PropOrNull $Raw 'LocationGroupId')
        }
        elseif ($null -ne $idRaw) { [int]$idRaw }
        else { 0 }

    $parentGroup = Get-PropOrNull $Raw 'ParentLocationGroup'
    $parentRaw = if ($null -ne $parentGroup) { Get-PropOrNull $parentGroup 'Id' } else { $null }
    if ($null -eq $parentRaw) { $parentRaw = Get-PropOrNull $Raw 'ParentId' }
    if ($null -eq $parentRaw) { $parentRaw = Get-PropOrNull $Raw 'ParentLocationGroupId' }
    if ($null -eq $parentRaw) { $parentRaw = Get-PropOrNull $Raw 'ParentOrganizationGroupId' }
    $parentValue =
        if ($null -ne $parentRaw -and $parentRaw -is [pscustomobject]) {
            $v = Get-PropOrNull $parentRaw 'Value'
            if ($null -ne $v) { [int]$v } else { $null }
        }
        elseif ($null -ne $parentRaw) { [int]$parentRaw }
        else { $null }

    [pscustomobject]@{
        Name              = (Get-PropOrNull $Raw 'Name')
        GroupId           = (Get-PropOrNull $Raw 'GroupId')
        Id                = $idValue
        Uuid              = (Get-PropOrNull $Raw 'Uuid')
        ParentId          = $parentValue
        # WS1's own classification for this Org Group (e.g. "Customer",
        # "Container", "Partner") -- straight off the /children record, same
        # as Name/GroupId/Uuid above.
        LocationGroupType = (Get-PropOrNull $Raw 'LocationGroupType')
        # Users/Admins/Devices ride along on the same /children record CONFIRMED
        # against a live tenant (2026-07-23) -- free per-OG stats, no extra call.
        Users             = Get-IntOrNull -Raw $Raw -Name 'Users'
        Admins            = Get-IntOrNull -Raw $Raw -Name 'Admins'
        Devices           = Get-IntOrNull -Raw $Raw -Name 'Devices'
    }
}

# WS1 emits these as numeric-looking strings on the /children record (e.g.
# "Users": "9") rather than JSON numbers -- parse defensively either way.
function Get-IntOrNull {
    param($Raw, [Parameter(Mandatory)] [string] $Name)
    $v = Get-PropOrNull $Raw $Name
    if ($null -eq $v) { return $null }
    if ($v -is [int] -or $v -is [long]) { return [int]$v }
    if ($v -is [string] -and $v -match '^-?\d+$') { return [int]$v }
    $null
}

# ──────────────────────────── Ownership / inheritance ─────────────────────

# Port of superposition-private's ownedByOg (lib/ws1-categories.ts), which
# already runs this exact filter against live WS1 tenants in production. Many
# WS1 search endpoints return everything *visible* at an OG, which includes
# items actually defined at a PARENT OG and merely inherited downward -- without
# this filter every node from the parent down the tree repeats the same
# resource counts. Rows that carry no ownership field at all are kept (not
# dropped), so an older tenant/endpoint without ownership info never drops to a
# false zero.
function Get-RowOwnerOgId {
    param($Raw)
    # snake_case variants (organization_group_id, location_group_id) added
    # 2026-07-24: some WS1 v1 endpoints (e.g. /api/mdm/groups/{uuid}/scripts'
    # SearchResults rows) stamp ownership in snake_case, not camelCase/
    # PascalCase -- confirmed against a live tenant where Scripts rows carry
    # organization_group_uuid only. Ported from superposition-private's
    # rowOwnerOgId (lib/ws1-categories.ts), which already checks both.
    foreach ($name in @(
        'OrganizationGroupId', 'organizationGroupId', 'organization_group_id',
        'LocationGroupId', 'locationGroupId', 'location_group_id',
        'ManagedByOrganizationGroupId', 'ManagedByOrganizationGroupID', 'managedByOrganizationGroupId'
    )) {
        $v = Get-PropOrNull $Raw $name
        if ($null -eq $v) { continue }
        if ($v -is [pscustomobject]) {
            $inner = Get-PropOrNull $v 'Value'
            if ($null -ne $inner) { return [int]$inner }
            continue
        }
        if ($v -is [int] -or $v -is [long]) { return [int]$v }
        if ($v -is [string] -and $v -match '^-?\d+$') { return [int]$v }
    }
    $null
}

function Get-RowOwnerOgUuid {
    param($Raw)
    # snake_case variant (organization_group_uuid) added 2026-07-24 -- see
    # Get-RowOwnerOgId's comment above for why (same live-tenant finding,
    # same superposition-private port).
    foreach ($name in @(
        'OrganizationGroupUuid', 'organizationGroupUuid', 'organization_group_uuid',
        'LocationGroupUuid', 'locationGroupUuid', 'location_group_uuid',
        'ManagedByOrganizationGroupUuid', 'managedByOrganizationGroupUuid'
    )) {
        $v = Get-PropOrNull $Raw $name
        if ($v -is [string] -and $v -ne '') { return $v }
    }
    $null
}

function Test-OwnedByOg {
    param($Raw, [int] $OgId, [string] $OgUuid = '')
    $ownerId = Get-RowOwnerOgId $Raw
    if ($null -ne $ownerId) { return $ownerId -eq $OgId }
    $ownerUuid = Get-RowOwnerOgUuid $Raw
    if ($null -ne $ownerUuid -and $OgUuid) { return $ownerUuid.ToLowerInvariant() -eq $OgUuid.ToLowerInvariant() }
    $true
}

# ──────────────────────────── Generic fetch helpers ───────────────────────

# Pages BaseUri (which must already carry a `?`-prefixed query string or none)
# via page=0,1,2… until a page comes back shorter than PageSize or MaxPages is
# hit. Every item is passed through Compress if given, so a whole-tree walk
# doesn't balloon the persisted probe output with full raw config payloads —
# this feature only needs enough per-item detail for a hover-card list (name +
# id), not full config bodies. Returns {items, rawItems, truncated, error} —
# `items` is the compressed {name,id} summary this function has always
# returned; `rawItems` (added 2026-07-24) is the SAME set of ownership-
# filtered rows before compression, one-to-one with `items`, so a caller that
# needs full fidelity (ExtractBlueprint.ps1's blueprint export,
# DeviceFacts.ps1's filtered health checks) can reuse this single fetch
# instead of re-querying WS1 for data this module already has in memory --
# see Get-OrgGroupResourceInventory's -RawSink param and Common.ps1's
# Get-CachedRawItems for how that reuse is wired up. `truncated` is true only
# when MaxPages was hit (a real cap, not an error); error is set only when the
# very first page request threw, so a genuinely-empty category (successful
# call, zero rows) is never confused with a failed one -- added 2026-07-24
# after a live-tenant run silently reported 0 for several categories that a
# sibling code path proved were non-empty; a swallowed exception was
# indistinguishable from a real zero until this field existed.
function Get-UemPaginatedData {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $BaseUri,
        [Parameter(Mandatory)] [string] $ArrayNodeName,
        [int] $PageSize = 500,
        [int] $MaxPages = 20,
        [scriptblock] $Compress,
        [string] $Accept = 'application/json;version=2'
    )
    $sep = if ($BaseUri -match '\?') { '&' } else { '?' }
    $all = [System.Collections.Generic.List[object]]::new()
    $allRaw = [System.Collections.Generic.List[object]]::new()
    $page = 0
    $truncated = $false
    $error = $null
    while ($true) {
        $url = "$BaseUri$sep" + "page=$page&pagesize=$PageSize"
        try {
            $res = Invoke-Ws1Uem -Ctx $Ctx -Path $url -Accept $Accept
        } catch {
            if ($page -eq 0) { $error = Format-UemError $_ }
            break
        }
        if ($null -eq $res) { break }
        $data = Get-PropOrNull $res $ArrayNodeName
        if ($null -eq $data) { $data = Get-PropOrNull $res 'Results' }
        if ($null -eq $data) { $data = Get-PropOrNull $res 'Items' }
        # ProfileList CONFIRMED against a live tenant (2026-07-24, via Wingman):
        # /API/mdm/profiles/search actually wraps rows under `ProfileList`, not
        # `Profiles` -- the ArrayNodeName this function was called with for the
        # deviceProfiles category. That mismatch meant deviceProfiles always
        # fell through to zero for that tenant despite 18 real profiles
        # existing. Tried as a universal fallback (like Get-UemModernFeatureData's
        # SearchResults/result_set) since Get-UemPaginatedData only accepts one
        # ArrayNodeName per call site, and every other category's page shape is
        # unverified against a live tenant anyway (see this file's header).
        if ($null -eq $data) { $data = Get-PropOrNull $res 'ProfileList' }
        if ($null -eq $data) { break }
        $arr = @($data)
        foreach ($item in $arr) {
            # $Compress returning $null means "filtered out" (e.g. inherited
            # from a parent OG, not owned here) -- see Test-OwnedByOg. The raw
            # item is kept alongside its summary only when it survives that
            # same filter, so rawItems and items stay in lockstep.
            if ($Compress) {
                $summary = & $Compress $item
                if ($null -ne $summary) { $all.Add($summary); $allRaw.Add($item) }
            } else { $all.Add($item); $allRaw.Add($item) }
        }
        if ($arr.Count -lt $PageSize) { break }
        $page++
        if ($page -ge $MaxPages) { $truncated = $true; break }
    }
    @{ items = @($all); rawItems = @($allRaw); truncated = $truncated; error = $error }
}

# Tries each (path, resultNodeName) pair in sequence — same try-in-sequence,
# prefer-first-success idiom Resolve-OrganizationGroup already uses — for
# endpoints known to vary in path/wrapper-key across UEM console versions.
# CandidatePaths and CandidateResultNodeNames must be the same length; pairs
# are matched by index. Returns {items, rawItems, error} -- rawItems mirrors
# Get-UemPaginatedData's field (see its doc comment for why); error (set only
# when every candidate failed) lets ModernResourceCategory tell "genuinely
# nothing here" apart from "every request errored" instead of collapsing both
# to a bare 0, same rationale as Get-UemPaginatedData's `error` field above.
function Get-UemModernFeatureData {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string[]] $CandidatePaths,
        [Parameter(Mandatory)] [string[]] $CandidateResultNodeNames,
        [scriptblock] $Compress,
        # Several MDM V1-only GET endpoints (Profiles, SmartGroups, Compliance
        # Policies -- CONFIRMED 2026-07-24) silently return an empty/mismatched
        # body under this function's version=2 default rather than erroring,
        # since no GET v2 exists for them at all. Callers whose docs show only
        # a V1 GET should pass 'application/json;version=1' explicitly.
        [string] $Accept = 'application/json;version=2'
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $CandidatePaths.Count; $i++) {
        try {
            $res = Invoke-Ws1Uem -Ctx $Ctx -Path $CandidatePaths[$i] -Accept $Accept
        } catch {
            $errors.Add("$($CandidatePaths[$i]): $(Format-UemError $_)")
            continue
        }
        if ($null -eq $res) { continue }
        $nodeName = $CandidateResultNodeNames[$i]
        $data = if ($nodeName) { Get-PropOrNull $res $nodeName } else { $null }
        if ($null -eq $data) { $data = Get-PropOrNull $res 'Results' }
        if ($null -eq $data) { $data = Get-PropOrNull $res 'Items' }
        # Confirmed real result keys for the two categories this module has
        # verified against a live tenant (2026-07-24) -- SearchResults for
        # Scripts, result_set for Sensors -- tried as universal fallbacks
        # before the bare-array check below, since a candidate's declared
        # NodeName can miss whichever of the two shapes the tenant actually
        # returns for that specific path.
        if ($null -eq $data) { $data = Get-PropOrNull $res 'SearchResults' }
        if ($null -eq $data) { $data = Get-PropOrNull $res 'result_set' }
        if ($null -eq $data -and $res -is [array]) { $data = $res }
        if ($null -eq $data) { continue }
        $arr = @($data)
        # See Get-UemPaginatedData -- $Compress returning $null filters the row out.
        if ($Compress) {
            $itemsList = [System.Collections.Generic.List[object]]::new()
            $rawList = [System.Collections.Generic.List[object]]::new()
            foreach ($it in $arr) {
                $summary = & $Compress $it
                if ($null -ne $summary) { $itemsList.Add($summary); $rawList.Add($it) }
            }
            return @{ items = @($itemsList); rawItems = @($rawList); error = $null }
        }
        return @{ items = $arr; rawItems = $arr; error = $null }
    }
    $err = if ($errors.Count -gt 0) { $errors -join '; ' } else { $null }
    @{ items = @(); rawItems = @(); error = $err }
}

# Shrinks a raw resource item down to {name, id} for the hover-card list —
# deliberately dropping full config payloads (unlike a full-blueprint-export
# use case, a topology view only needs enough to label the item). Tries the
# common name-ish fields in order.
# Candidate field names widened 2026-07-24 after a live tenant upload hit a
# schema error on organizationGroupTree.resources.deviceProfiles.items.0.id:
# real Profile rows carry `ProfileId` (plain int) and `ProfileName`, not
# `Name`/`Id` -- and separately, real Application rows produced {name: null,
# id: null} because the actual raw field names (application_name / uuid,
# confirmed via superposition-private's already-in-production projectApp,
# which every WS1-facing client here defers to for exact raw field spellings
# over any reshaped/normalized view a debugging tool might show) never
# matched this function's old PascalCase-only guesses. Order matters: more
# specific/reliable spellings first.

# Reduces a raw platform/OS string to the same three-bucket vocabulary
# stats.platforms already uses (windows/apple/android, see
# Get-OrgGroupPlatformCounts) -- substring match, not an exact-value
# enumeration, since WS1 is observed to spell this differently across
# features and API versions (e.g. 'WinRT' vs 'Win7AndOlder' vs 'Windows';
# 'AppleOsX' vs 'AppleIos' vs 'Apple' vs 'macOS'/'iOS'). Anything that
# doesn't match one of the three (ChromeOS, Linux, an unrecognized value, or
# $null) intentionally returns $null rather than guessing -- a 4th bucket has
# no home in this feature's platform vocabulary, and forcing one of the three
# would be a fabricated answer, not a real one.
function ConvertTo-ResourcePlatformKey {
    param($Raw)
    if ($null -eq $Raw -or $Raw -isnot [string] -or $Raw -eq '') { return $null }
    $s = $Raw.ToLowerInvariant()
    if ($s -match 'win') { return 'windows' }
    if ($s -match 'apple|ios|mac|osx') { return 'apple' }
    if ($s -match 'android') { return 'android' }
    $null
}

function ConvertTo-ResourceItemSummary {
    param($Item, [string] $KnownPlatform = $null)
    $name = $null
    foreach ($key in @(
        'name', 'application_name', 'ApplicationName', 'display_name', 'DisplayName',
        'ProfileName', 'SmartGroupName', 'scriptName', 'sensorName', 'Name',
        'update_name', 'UpdateName', 'policy_name', 'PolicyName', 'authority_name', 'rule_name'
    )) {
        $v = Get-PropOrNull $Item $key
        if ($v -is [string] -and $v -ne '') { $name = $v; break }
    }
    $idRaw = $null
    foreach ($key in @(
        'uuid', 'Uuid', 'script_uuid', 'sensor_uuid', 'ProfileUuid', 'SmartGroupUuid',
        'ProfileId', 'ApplicationId', 'SmartGroupID', 'Id', 'id'
    )) {
        $v = Get-PropOrNull $Item $key
        if ($null -ne $v) { $idRaw = $v; break }
    }
    # WS1 frequently nests numeric ids as {Value: N} (seen on /children,
    # Applications, and elsewhere) -- unwrap regardless of which candidate
    # field matched, since the schema only accepts a plain string/number/null.
    $id =
        if ($idRaw -is [pscustomobject]) {
            $inner = Get-PropOrNull $idRaw 'Value'
            if ($null -ne $inner) { $inner } else { $null }
        } else { $idRaw }
    # $KnownPlatform (set by a caller that already knows for certain which
    # platform this row came from, e.g. Get-OrgGroupApps' own per-platform
    # fetch loop) always wins over guessing from the row's own fields -- see
    # this file's 2026-07-27 status note above for the confidence tiers this
    # implements. Falls through to a best-effort field-name search only when
    # the caller doesn't already know. Checked via [string]::IsNullOrEmpty,
    # not `$null -eq $platformRaw` -- a [string]-typed parameter defaulted to
    # $null is silently coerced to '' by PowerShell itself, so the naive null
    # check never fires and a caller with no known platform would otherwise
    # always skip the best-effort search below.
    $platformRaw = $KnownPlatform
    if ([string]::IsNullOrEmpty($platformRaw)) {
        foreach ($key in @('Platform', 'PlatformType', 'platform', 'platform_type', 'DeviceType')) {
            $v = Get-PropOrNull $Item $key
            if ($v -is [string] -and $v -ne '') { $platformRaw = $v; break }
        }
    }
    [ordered]@{ name = $name; id = $id; platform = (ConvertTo-ResourcePlatformKey $platformRaw) }
}

# GET /API/mam/apps/search per platform (WinRT, AppleOsX) -- CONFIRMED shape,
# ported from superposition-private's fetchAppItems. IncludeAppsFromParentOgs=
# false asks WS1 to already exclude parent-inherited apps, but that flag alone
# isn't reliable on every tenant, so $Compress's Test-OwnedByOg check still
# applies on top of it (matches the reference's own defensive double-check).
function Get-OrgGroupApps {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId,
        [Parameter(Mandatory)] [scriptblock] $Compress
    )
    $items = [System.Collections.Generic.List[object]]::new()
    $rawItems = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($platform in @('WinRT', 'AppleOsX')) {
        try {
            $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mam/apps/search?IncludeAppsFromParentOgs=false&LocationGroupId=$OrganizationGroupId&platform=$platform&pagesize=500"
        } catch {
            $errors.Add("$($platform): $(Format-UemError $_)")
            continue
        }
        if ($null -eq $r) { continue }
        $rows = Get-PropOrNull $r 'applications'
        if ($null -eq $rows) { $rows = Get-PropOrNull $r 'Application' }
        if ($null -eq $rows) { $rows = Get-PropOrNull $r 'Applications' }
        # Which platform this row came from is already known for certain from
        # this loop itself (WinRT -> windows, AppleOsX -> apple) -- overwrite
        # rather than let $Compress (ConvertTo-ResourceItemSummary via the
        # shared $compress scriptblock) guess it from the row's own fields,
        # since a guess would be strictly less reliable than what's already
        # known here.
        $knownPlatform = ConvertTo-ResourcePlatformKey $platform
        foreach ($row in @($rows)) {
            $summary = & $Compress $row
            if ($null -ne $summary) {
                $summary.platform = $knownPlatform
                $items.Add($summary); $rawItems.Add($row)
            }
        }
    }
    # error only surfaces when EVERY platform request failed -- one platform
    # 404ing while the other succeeds is a normal "no Apple apps here", not a
    # collection failure.
    $err = if ($errors.Count -ge 2) { $errors -join '; ' } else { $null }
    @{ items = @($items); rawItems = @($rawItems); error = $err }
}

# GET /API/mdm/smartgroups/search -- CONFIRMED shape (version=1 header
# required), ported from superposition-private's fetchSmartGroupItems. Tenants
# vary on which OG-scope query param the search actually honours, so try
# `organizationgroupid` first and only fall back to `managedbyorganizationgroupid`
# if that came back empty.
function Get-OrgGroupSmartGroups {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId,
        [Parameter(Mandatory)] [scriptblock] $Compress,
        [int] $MaxPages = 20
    )
    $lastResult = $null
    foreach ($ogParam in @('organizationgroupid', 'managedbyorganizationgroupid')) {
        $result = Get-UemPaginatedData -Ctx $Ctx -BaseUri "/API/mdm/smartgroups/search?$ogParam=$OrganizationGroupId" `
            -ArrayNodeName 'SmartGroups' -MaxPages $MaxPages -Accept 'application/json;version=1' -Compress $Compress
        if (@($result.items).Count -gt 0) { return $result }
        $lastResult = $result
    }
    # Both ogParam variants came back empty -- surface whichever attempt's
    # error is present (a real failure) rather than silently reporting 0.
    @{ items = @(); rawItems = @(); truncated = $false; error = $lastResult.error }
}

# GET /API/mdm/devices/search?platform=X&pagesize=1, reading just the `Total`
# -- CONFIRMED pattern, ported from superposition-private's countDevicesByOs.
# WS1's platform filter is coarse: Apple covers iOS+macOS combined (no
# macOS-only filter exists at the search layer). Android extends the same
# confirmed endpoint/param shape by analogy -- not independently verified
# against a live tenant, but degrades to "absent" on failure like everything
# else in this module rather than erroring the whole probe run.
function Get-OrgGroupPlatformCounts {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId
    )
    $platforms = [ordered]@{}
    foreach ($p in @(
        @{ key = 'windows'; param = 'WinRT' }
        @{ key = 'apple';   param = 'Apple' }
        @{ key = 'android'; param = 'Android' }
    )) {
        try {
            $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mdm/devices/search?organizationgroupid=$OrganizationGroupId&platform=$($p.param)&pagesize=1"
            $total = Get-PropOrNull $r 'Total'
            if ($null -ne $total) { $platforms[$p.key] = [int]$total }
        } catch { }
    }
    $platforms
}

# GET /API/mdm/devices/search?organizationgroupid=X&pagesize=1 (no platform
# filter), reading `Total` -- same CONFIRMED endpoint/pattern as
# Get-OrgGroupPlatformCounts, just unfiltered for an all-platform aggregate
# (covers platforms outside the windows/apple/android trio Get-OrgGroupPlatformCounts
# tracks, e.g. ChromeOS). Returns $null (not 0) on failure, so New-TreeNode's
# null-vs-zero distinction still holds when this call itself errors.
function Get-OrgGroupDeviceCount {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId
    )
    try {
        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mdm/devices/search?organizationgroupid=$OrganizationGroupId&pagesize=1"
        $total = Get-PropOrNull $r 'Total'
        if ($null -ne $total) { return [int]$total }
    } catch { }
    $null
}

# GET /api/system/users/search?organizationgroupid=X&pagesize=1, reading
# `Total` -- CONFIRMED pattern, ported from superposition-private's countUsers
# (lib/ws1-population.ts). That reference's own comment notes this endpoint
# "only speaks API v1 (v2 returns a 500 on this tenant)" -- Accept is pinned
# to version=1 here for the same reason, not left at this module's version=2
# default. Added 2026-07-24 to replace relying on the /children record's
# `Users` field, which a live tenant run showed can simply be absent.
function Get-OrgGroupUserCount {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId
    )
    try {
        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/api/system/users/search?organizationgroupid=$OrganizationGroupId&pagesize=1" -Accept 'application/json;version=1'
        $total = Get-PropOrNull $r 'Total'
        if ($null -ne $total) { return [int]$total }
        foreach ($key in @('Users', 'UserList')) {
            $rows = Get-PropOrNull $r $key
            if ($null -ne $rows) { return @($rows).Count }
        }
    } catch { }
    $null
}

# GET /api/system/admins/search?organizationgroupid=X&pagesize=1 -- endpoint
# CONFIRMED to exist (System V1/V2 AdminsV1_SearchAsync / AdminsV2_SearchAsync
# per the Omnissa UEM OpenAPI spec), but its response shape is NOT
# independently verified against a live tenant the way Users/Devices are
# (no reference implementation in superposition-private to port, which only
# tracks Users/Devices as read-only "population", never Admins). Mirrors the
# Users pattern (organizationgroupid + pagesize=1, version=1 Accept, Total-
# then-row-count fallback) as the most consistent guess. Degrades to $null
# on failure like every other stat here rather than erroring the probe run.
function Get-OrgGroupAdminCount {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId
    )
    try {
        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/api/system/admins/search?organizationgroupid=$OrganizationGroupId&pagesize=1" -Accept 'application/json;version=1'
        $total = Get-PropOrNull $r 'Total'
        if ($null -ne $total) { return [int]$total }
        foreach ($key in @('Admins', 'AdminUsers', 'AdminList')) {
            $rows = Get-PropOrNull $r $key
            if ($null -ne $rows) { return @($rows).Count }
        }
    } catch { }
    $null
}

# ──────────────────────────── Per-OG resource inventory ───────────────────

# One entry per category: {count, items, truncated?}. Zero-count categories
# are still included here (the frontend/consumer decides whether to hide
# zero-count pills) — this layer just reports what it found.
# ── Endpoint fixes (ws1-env-compare, 2026-10-20) ─────────────────────────────
# Checked against the UEM API reference (via Wingman's search_api_reference)
# after a live run on two tenants returned 404/400 for seven categories:
#  - Books: /API/mam/books/search is not a documented endpoint. Books are
#    returned by GET /api/mam/apps/search ("applications or books ... filters
#    including type"). The filter value `type=Book` is an ASSUMPTION (the
#    reference lists the filter but not its values) -- verify on a live tenant.
#  - Device Updates: no longer collected (removed 2026-10-20, not useful
#    for comparing configuration).
#  - Staging: /API/mdm/staging/search is not documented (/api/mdm/staging is
#    POST-only). The documented list is GET
#    /api/mdm/product-components/staging-bundles/search, filtered by
#    organization group UUID; parameter name not in the reference, both
#    spellings tried. ASSUMPTION: staging bundles are what this category means.
#  - Baselines: GET /API/mdm/groups/{ogUuid}/baselines (path CONFIRMED by the
#    user against a live tenant, 2026-10-20; not in the API reference). The
#    Accept version and response key are unverified, so v1 then v2 and the
#    common list keys are tried. /api/mdm/baselines/templates is NOT used: it
#    is the vendor template catalog, identical on every tenant.
#  - Windows Patch Policies (new category): POST
#    /API/mdm/targeted-system-updates/search with a JSON filter body (request
#    shape CONFIRMED by the user against a live tenant, 2026-10-20). A search,
#    not a change: it reads only. Paged from page 1. Accept version and
#    response key unverified, so v1 then v2 and common list keys are tried.
#  - Certificate Authorities (replaces Certificates): GET
#    /API/mdm/groups/{ogUuid}/picklists/certificate-authorities (MDM V2 in the
#    reference; response shape CONFIRMED by the user, 2026-10-20:
#    {authorities: [{authority_uuid, authority_name}]}). Names and IDs only, no
#    settings. CAs UEM generates itself are left out, see
#    Test-GeneratedCertificateAuthority. No documented endpoint lists
#    certificates themselves for an Org Group.
#  - Workspace ONE Assist (new): GET /API/system/remote-management/
#    organization-groups/{ogUuid}/configurations?type=DefaultConfigurations&smart_group_uuid=
#    (documented: AssistConfigurationV1_GetDefaultConfigurationAsync, System V1;
#    response shape CONFIRMED by the user, 2026-10-20: {status_code,
#    status_message, configuration: [{rule_uuid, permission, rule_name,
#    children: [...]}]}). One item per top-level rule. What each `permission`
#    number means isn't documented, so values are compared as returned.
#  - Phased Deployment Templates (new): GET
#    /API/mdm/groups/{ogUuid}/phased-deployments/templates/search (path and
#    response shape CONFIRMED by the user, 2026-10-20: {total_count,
#    current_count, max_allowed_count, items: [{uuid, organization_group_uuid,
#    name, description, smart_group_uuids, phase_count, ...}]}). A tenant
#    allows at most 100 templates (max_allowed_count), so one call is enough.
#    Each template's detail, with its phases, comes from GET
#    /API/mdm/groups/{ogUuid}/phased-deployments/templates/{uuid} (CONFIRMED
#    by the user, same date). The search's method isn't confirmed: GET is tried
#    first, then POST with a paging body and with an empty one.
#  - Tunnel Configurations (path CONFIRMED by the user against a live
#    tenant, 2026-10-20, none of them in the API reference):
#      configurations  GET /API/mdm/tunnel/configurations?group-uuid={og}, then
#                      GET /API/mdm/tunnel/configurations/{uuid} for each
#    Tunnel applications, traffic rules and profiles were removed
#    (2026-10-20): both test tenants returned 401 for them.
#    Accept versions and response keys are unverified; v1 then v2 and common
#    keys are tried. The old /API/mdm/tunnel/configurations?organizationgroupid=
#    call returned 400 on both test tenants.
# Each returns @{ items; rawItems; error } like Get-UemPaginatedData.

function Get-RowsFromResponse {
    param($Res, [string[]] $NodeNames)
    if ($null -eq $Res) { return $null }
    foreach ($n in @($NodeNames) + @('Results', 'Items', 'items', 'SearchResults', 'result_set', 'Data', 'data')) {
        if (-not $n) { continue }
        $v = Get-PropOrNull $Res $n
        if ($null -ne $v) { return , @($v) }
    }
    if ($Res -is [array]) { return , @($Res) }
    $null
}

function Add-RowsCompressed {
    param($Rows, [scriptblock] $Compress, $Items, $RawItems)
    foreach ($row in @($Rows)) {
        if ($null -eq $row) { continue }
        if ($Compress) {
            $summary = & $Compress $row
            if ($null -ne $summary) { $Items.Add($summary); $RawItems.Add($row) }
        } else { $Items.Add($row); $RawItems.Add($row) }
    }
}

# Endpoints differ between UEM versions, so a 404 can mean two things: the
# endpoint exists and there's nothing to return, or this UEM version doesn't
# have the endpoint at all. Treating the second as "none configured" would
# report everything in a newer environment as missing from an older one.
#
# ASSUMPTION (UEM's ASP.NET routing): a route that doesn't exist answers 405,
# or 404 with an empty or HTML body, or a body saying "No HTTP resource was
# found" / "No type was found" / "No action was found". An endpoint that
# exists answers its own 404s with a structured UEM error (errorCode/message).
$script:EndpointMissingMarker = '[endpoint not available on this UEM version]'

function Test-UemEndpointMissing {
    param($ErrorRecord)
    $msg = "$($ErrorRecord.Exception.Message)"
    if ($msg -match '\b405\b') { return $true }
    if ($msg -notmatch '\b404\b') { return $false }
    $body = "$($ErrorRecord.ErrorDetails.Message)".Trim()
    if (-not $body) { return $true }
    if ($body -match '(?i)<html|No HTTP resource was found|No type was found|No action was found') { return $true }
    $false
}

# The error text recorded for a failed call, marked when the endpoint itself
# is missing on this UEM version.
function Format-UemError {
    param($ErrorRecord)
    $msg = "$($ErrorRecord.Exception.Message)"
    if (Test-UemEndpointMissing $ErrorRecord) { "$msg $($script:EndpointMissingMarker)" } else { $msg }
}

# True when every recorded error is a 404 from an endpoint that exists, i.e.
# it answered "nothing here" rather than failing.
function Test-OnlyNotFound {
    param([string] $ErrorText)
    if (-not $ErrorText) { return $false }
    foreach ($part in ($ErrorText -split '; ')) {
        if ($part -notmatch '\b404\b' -or $part.Contains($script:EndpointMissingMarker)) { return $false }
    }
    $true
}

# True when the endpoint is missing on this UEM version: every error is marked
# as such, or is a 406 from trying an API version alongside one.
function Test-OnlyEndpointMissing {
    param([string] $ErrorText)
    if (-not $ErrorText -or -not $ErrorText.Contains($script:EndpointMissingMarker)) { return $false }
    foreach ($part in ($ErrorText -split '; ')) {
        if (-not ($part.Contains($script:EndpointMissingMarker) -or $part -match '\b406\b')) { return $false }
    }
    $true
}

function Get-OrgGroupBooks {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $OrganizationGroupId, [scriptblock] $Compress)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    try {
        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/api/mam/apps/search?type=Book&IncludeAppsFromParentOgs=false&LocationGroupId=$OrganizationGroupId&pagesize=500" -Accept 'application/json;version=1'
    } catch {
        $msg = Format-UemError $_
        # A 404 from this (existing) endpoint is how it reports "no matches".
        if (Test-OnlyNotFound $msg) { return @{ items = @(); rawItems = @(); error = $null } }
        return @{ items = @(); rawItems = @(); error = $msg }
    }
    $rows = Get-RowsFromResponse $r @('applications', 'Application', 'Applications', 'Books')
    # Keep only rows the API marks as books, when it says; a response that
    # ignored the type filter would otherwise list every app as a book.
    $rows = @($rows | Where-Object {
        $t = Get-PropOrNull $_ 'type'; if ($null -eq $t) { $t = Get-PropOrNull $_ 'Type' }
        $at = Get-PropOrNull $_ 'application_type'; if ($null -eq $at) { $at = Get-PropOrNull $_ 'ApplicationType' }
        ($null -eq $t -and $null -eq $at) -or ("$t$at" -match '(?i)book')
    })
    Add-RowsCompressed $rows $Compress $items $raw
    @{ items = @($items); rawItems = @($raw); error = $null }
}

function Get-OrgGroupStagingBundles {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $sawEmpty = $false
    foreach ($q in @("organizationGroupUuid=$OrganizationGroupUuid", "organization_group_uuid=$OrganizationGroupUuid")) {
      foreach ($accept in @('application/json;version=1', 'application/json;version=2')) {
        $path = "/api/mdm/product-components/staging-bundles/search?$q&page=0&pagesize=500"
        try { $r = Invoke-Ws1Uem -Ctx $Ctx -Path $path -Accept $accept }
        catch { $errors.Add("$path ($accept): $(Format-UemError $_)"); continue }
        $rows = Get-RowsFromResponse $r @('staging_bundles', 'StagingBundles', 'search_results', 'Staging')
        if ($null -eq $rows) { continue }
        # An empty answer may only mean the wrong API version (UEM can return
        # 200 with an empty list), so keep trying and settle for empty last.
        if (@($rows).Count -eq 0) { $sawEmpty = $true; continue }
        Add-RowsCompressed $rows $Compress $items $raw
        return @{ items = @($items); rawItems = @($raw); error = $null }
      }
    }
    if ($sawEmpty) { return @{ items = @(); rawItems = @(); error = $null } }
    $err = if ($errors.Count) { $errors -join '; ' } else { $null }
    if (Test-OnlyNotFound $err) { $err = $null }
    @{ items = @(); rawItems = @(); error = $err }
}

function Get-OrgGroupBaselines {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $path = "/API/mdm/groups/$OrganizationGroupUuid/baselines"
    $sawEmpty = $null
    foreach ($accept in @('application/json;version=1', 'application/json;version=2')) {
        try { $r = Invoke-Ws1Uem -Ctx $Ctx -Path $path -Accept $accept }
        catch { $errors.Add("$path ($accept): $(Format-UemError $_)"); continue }
        $rows = Get-RowsFromResponse $r @('Baselines', 'baselines', 'BaselineList', 'baseline_list')
        if ($null -eq $rows) { continue }
        # An empty answer may only mean the wrong API version (UEM can return
        # 200 with an empty list), so keep trying and settle for empty last.
        if (@($rows).Count -eq 0) { if (-not $sawEmpty) { $sawEmpty = $accept }; continue }
        Add-RowsCompressed $rows $Compress $items $raw
        return @{ items = @($items); rawItems = @($raw); error = $null }
    }
    if ($sawEmpty) { return @{ items = @(); rawItems = @(); error = $null } }
    $err = if ($errors.Count) { $errors -join '; ' } else { $null }
    # A 404 on this endpoint means no baselines at this Org Group.
    if (Test-OnlyNotFound $err) { $err = $null }
    @{ items = @(); rawItems = @(); error = $err }
}

function Get-OrgGroupWindowsPatchPolicies {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress, [int] $PageSize = 100, [int] $MaxPages = 50)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $path = '/API/mdm/targeted-system-updates/search'
    $accept = $null
    for ($page = 1; $page -le $MaxPages; $page++) {
        $body = [ordered]@{
            filter = [ordered]@{
                organization_group_uuid = $OrganizationGroupUuid
                device_type             = 'WIN_RT'
                search_text             = ''
                status                  = @()
                smart_group_uuids       = @()
                version_status          = 'CURRENT'
            }
            page       = $page
            page_size  = $PageSize
            sort_by    = 'UPDATE_NAME'
            sort_order = 'DESC'
        }
        $r = $null; $rows = $null
        $tryAccepts = if ($accept) { @($accept) } else { @('application/json;version=1', 'application/json;version=2') }
        foreach ($a in $tryAccepts) {
            try { $try = Invoke-Ws1Uem -Ctx $Ctx -Path $path -Method 'POST' -Body $body -Accept $a }
            catch { $errors.Add("POST $path ($a): $(Format-UemError $_)"); continue }
            $tryRows = Get-RowsFromResponse $try @('targeted_system_updates', 'TargetedSystemUpdates', 'updates', 'results', 'search_results', 'SearchResults')
            # Keep the first answer, but prefer a later one that has rows: an
            # empty answer may only mean the wrong API version.
            if ($null -eq $r -or ((@($rows).Count -eq 0) -and @($tryRows).Count -gt 0)) { $r = $try; $rows = $tryRows; $accept = $a }
            if (@($tryRows).Count -gt 0) { break }
        }
        if (-not $accept) { break }
        if ($null -eq $rows) { break }
        Add-RowsCompressed $rows $Compress $items $raw
        if (@($rows).Count -lt $PageSize) { break }
    }
    if ($accept) { return @{ items = @($items); rawItems = @($raw); error = $null } }
    $err = if ($errors.Count) { $errors -join '; ' } else { $null }
    if (Test-OnlyNotFound $err) { $err = $null }
    @{ items = @(); rawItems = @(); error = $err }
}

# CAs UEM creates for its own features rather than ones an admin configured.
# ASSUMPTION, from one tenant's response (2026-10-20): a name that is a
# 32-character hex string (a GUID without dashes), or one starting
# "Printer and IoT Cert CA" (created by Printers and IoT). These are named
# randomly per tenant, so comparing them would flag every environment.
function Test-GeneratedCertificateAuthority {
    param([string] $Name)
    if (-not $Name) { return $false }
    ($Name -match '^[0-9a-fA-F]{32}$') -or ($Name -match '^(?i)Printer and IoT Cert CA')
}

function Get-OrgGroupCertificateAuthorities {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $path = "/API/mdm/groups/$OrganizationGroupUuid/picklists/certificate-authorities"
    $sawEmpty = $null
    foreach ($accept in @('application/json;version=2', 'application/json;version=1')) {
        try { $r = Invoke-Ws1Uem -Ctx $Ctx -Path $path -Accept $accept }
        catch { $errors.Add("$path ($accept): $(Format-UemError $_)"); continue }
        $rows = Get-RowsFromResponse $r @('authorities', 'Authorities', 'CertificateAuthorities')
        if ($null -eq $rows) { continue }
        # An empty answer may only mean the wrong API version (UEM can return
        # 200 with an empty list), so keep trying and settle for empty last.
        if (@($rows).Count -eq 0) { if (-not $sawEmpty) { $sawEmpty = $accept }; continue }
        $kept = @($rows | Where-Object { -not (Test-GeneratedCertificateAuthority ([string](Get-PropOrNull $_ 'authority_name'))) })
        Add-RowsCompressed $kept $Compress $items $raw
        return @{ items = @($items); rawItems = @($raw); error = $null }
    }
    if ($sawEmpty) { return @{ items = @(); rawItems = @(); error = $null } }
    $err = if ($errors.Count) { $errors -join '; ' } else { $null }
    if (Test-OnlyNotFound $err) { $err = $null }
    @{ items = @(); rawItems = @(); error = $err }
}

# One GET list read with Accept v1 then v2, 404 meaning none. Shared by the
# Tunnel categories, whose response shapes aren't documented.
function Get-UemListRead {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [Parameter(Mandatory)] [string] $Path, [string[]] $NodeNames, [scriptblock] $Compress)
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $sawEmpty = $null
    foreach ($accept in @('application/json;version=1', 'application/json;version=2')) {
        try { $r = Invoke-Ws1Uem -Ctx $Ctx -Path $Path -Accept $accept }
        catch { $errors.Add("$Path ($accept): $(Format-UemError $_)"); continue }
        $rows = Get-RowsFromResponse $r $NodeNames
        if ($null -eq $rows) { continue }
        # An empty answer may only mean the wrong API version (UEM can return
        # 200 with an empty list), so keep trying and settle for empty last.
        if (@($rows).Count -eq 0) { if (-not $sawEmpty) { $sawEmpty = $accept }; continue }
        Add-RowsCompressed $rows $Compress $items $raw
        return @{ items = @($items); rawItems = @($raw); error = $null; accept = $accept }
    }
    if ($sawEmpty) { return @{ items = @(); rawItems = @(); error = $null; accept = $sawEmpty } }
    $err = if ($errors.Count) { $errors -join '; ' } else { $null }
    if (Test-OnlyNotFound $err) { $err = $null }
    @{ items = @(); rawItems = @(); error = $err; accept = $null }
}

function Get-OrgGroupTunnelConfigurations {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    $og = [uri]::EscapeDataString($OrganizationGroupUuid)
    $list = Get-UemListRead -Ctx $Ctx -Path "/API/mdm/tunnel/configurations?group-uuid=$og" -NodeNames @('configurations', 'Configurations', 'TunnelConfigs', 'tunnel_configurations')
    if ($list.error) { return $list }
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    foreach ($row in @($list.rawItems)) {
        $uuid = $null
        foreach ($k in 'uuid', 'Uuid', 'configuration_uuid', 'ConfigurationUuid', 'tunnel_configuration_uuid', 'id', 'Id') {
            $v = Get-PropOrNull $row $k
            if ($v -and "$v" -match '^[0-9a-fA-F-]{36}$') { $uuid = [string]$v; break }
        }
        # Full settings when the detail call works; the list row otherwise.
        $record = $row
        if ($uuid) {
            foreach ($accept in @($list.accept, 'application/json;version=1', 'application/json;version=2') | Select-Object -Unique) {
                if (-not $accept) { continue }
                try { $d = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mdm/tunnel/configurations/$uuid" -Accept $accept } catch { continue }
                if ($null -ne $d) { $record = $d; break }
            }
        }
        Add-RowsCompressed @($record) $Compress $items $raw
    }
    @{ items = @($items); rawItems = @($raw); error = $null }
}

function Get-OrgGroupPhasedDeploymentTemplates {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    $base = "/API/mdm/groups/$([uri]::EscapeDataString($OrganizationGroupUuid))/phased-deployments/templates"
    $list = Get-UemListRead -Ctx $Ctx -Path "$base/search" -NodeNames @('items', 'templates', 'Templates')
    # The detail endpoint is confirmed; the search's method isn't. If GET finds
    # nothing, try it as a POST (UEM's other "search" endpoints are POSTs),
    # with a paging body then an empty one. ASSUMPTION: body shape.
    if (@($list.rawItems).Count -eq 0) {
        :post foreach ($body in @([ordered]@{ page = 1; page_size = 100 }, [ordered]@{})) {
            foreach ($accept in @('application/json;version=1', 'application/json;version=2')) {
                try { $r = Invoke-Ws1Uem -Ctx $Ctx -Path "$base/search" -Method 'POST' -Body $body -Accept $accept } catch { continue }
                $rows = Get-RowsFromResponse $r @('items', 'templates', 'Templates')
                if (@($rows).Count -gt 0) { $list = @{ items = @($rows); rawItems = @($rows); error = $null; accept = $accept }; break post }
            }
        }
    }
    if ($list.error -and @($list.rawItems).Count -eq 0) { return $list }
    $items = [System.Collections.Generic.List[object]]::new()
    $raw = [System.Collections.Generic.List[object]]::new()
    foreach ($row in @($list.rawItems)) {
        # The detail adds the phases; the search row is kept if it fails.
        $record = $row
        $uuid = [string](Get-PropOrNull $row 'uuid')
        if ($uuid) {
            foreach ($accept in @($list.accept, 'application/json;version=1', 'application/json;version=2') | Select-Object -Unique) {
                if (-not $accept) { continue }
                try { $d = Invoke-Ws1Uem -Ctx $Ctx -Path "$base/$uuid" -Accept $accept } catch { continue }
                if ($null -ne $d) { $record = $d; break }
            }
        }
        Add-RowsCompressed @($record) $Compress $items $raw
    }
    @{ items = @($items); rawItems = @($raw); error = $null }
}

function Get-OrgGroupAssistRules {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx, [string] $OrganizationGroupUuid, [scriptblock] $Compress)
    Get-UemListRead -Ctx $Ctx -Path "/API/system/remote-management/organization-groups/$([uri]::EscapeDataString($OrganizationGroupUuid))/configurations?type=DefaultConfigurations&smart_group_uuid=" `
        -NodeNames @('configuration', 'configurations', 'Configuration') -Compress $Compress
}

# Placeholder for a category the UEM API offers no Org Group-level read for.
function New-NoApiCategory {
    param([string] $Reason)
    [ordered]@{ count = 0; items = @(); noApi = $Reason }
}

function Get-OrgGroupResourceInventory {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [string] $OrganizationGroupId,
        # Not Mandatory: unlike Id (ConvertTo-OrgGroupNode always defaults it
        # to 0, never $null), a discovered child OG's Uuid can legitimately
        # come back $null if the /children response doesn't carry one for
        # every node (unverified response shape — see this file's header).
        # A Mandatory [string] param rejects both $null AND "" as invalid,
        # which would throw here on exactly that case; defaulting instead
        # just means the Uuid-keyed candidate endpoints below fail to match
        # and fall through (same as any other 404/format mismatch).
        [string] $OrganizationGroupUuid = '',
        [int] $MaxPages = 20,
        # Optional (added 2026-07-24 for cross-consumer dedup): when supplied,
        # every category's ownership-filtered RAW items (pre-compression, full
        # fidelity) are also written into this hashtable under the same
        # PascalCase keys ExtractBlueprint.ps1's rawBlueprintData already uses
        # (SmartGroups, DeviceProfiles, ...). Get-OrganizationGroupTree passes
        # one only when building the root node -- see Common.ps1's
        # Get-CachedRawItems for how ExtractBlueprint.ps1/DeviceFacts.ps1 read
        # it back out instead of re-fetching the same root-OG data themselves.
        # $null (the default) skips this entirely, so per-child-node calls
        # (which nobody else needs) don't pay any extra bookkeeping cost.
        [hashtable] $RawSink = $null
    )
    $og = $OrganizationGroupId
    $ogUuid = $OrganizationGroupUuid
    $ogIdInt = [int]$og
    # Returning $null filters the row out entirely -- see Test-OwnedByOg and
    # the Get-UemPaginatedData/Get-UemModernFeatureData null-skip above.
    $compress = {
        param($item)
        if (-not (Test-OwnedByOg -Raw $item -OgId $ogIdInt -OgUuid $ogUuid)) { return $null }
        ConvertTo-ResourceItemSummary $item
    }

    # `error` is set only when the fetch itself failed (every candidate/page
    # threw) -- distinct from a successful call that genuinely found nothing.
    # Added 2026-07-24; see Get-UemPaginatedData/Get-UemModernFeatureData's
    # doc comments for the live-tenant finding this guards against.
    # -ForcePlatform (added 2026-07-27): overwrites every item's `platform`
    # with a fixed value regardless of what ConvertTo-ResourceItemSummary's
    # own best-effort field guess produced -- for a category that's an
    # Apple-exclusive WS1 feature by product design (VppOrders, Books;
    # see this file's status note above), the platform is a known fact, not
    # something worth reading off the row at all.
    function ResourceCategory([hashtable] $Result, [string] $RawKey, [string] $ForcePlatform = $null) {
        if ($ForcePlatform) { foreach ($item in @($Result.items)) { $item.platform = $ForcePlatform } }
        $entry = [ordered]@{ count = @($Result.items).Count; items = @($Result.items); truncated = [bool]$Result.truncated }
        # Missing on this UEM version: neither an error nor "none configured".
        if (Test-OnlyEndpointMissing $Result.error) { $entry.unsupported = 'Not available on this UEM version.'; $entry.unsupportedDetail = $Result.error }
        elseif ($Result.error) { $entry.error = $Result.error }
        if ($RawSink -and $RawKey) { $RawSink[$RawKey] = @($Result.rawItems) }
        $entry
    }

    # Modern-feature categories don't report a `truncated` signal today (they
    # return the first successful candidate's full result, not a paged one) —
    # kept as a distinct helper from ResourceCategory so that's an explicit,
    # visible difference rather than a hidden default. -ForcePlatform: see
    # ResourceCategory's own comment above (same rationale, DropShipProvisioning
    # is this helper's Apple-exclusive category).
    function ModernResourceCategory([string[]] $CandidatePaths, [string[]] $CandidateResultNodeNames, [string] $Accept = 'application/json;version=2', [string] $RawKey, [string] $ForcePlatform = $null, [switch] $NotFoundIsEmpty) {
        $result = Get-UemModernFeatureData -Ctx $Ctx -Compress $compress -CandidatePaths $CandidatePaths -CandidateResultNodeNames $CandidateResultNodeNames -Accept $Accept
        # Documented endpoints that answer 404 when nothing is configured.
        if ($NotFoundIsEmpty -and (Test-OnlyNotFound $result.error)) { $result.error = $null }
        $items = @($result.items)
        if ($ForcePlatform) { foreach ($item in $items) { $item.platform = $ForcePlatform } }
        $entry = [ordered]@{ count = $items.Count; items = $items }
        if (Test-OnlyEndpointMissing $result.error) { $entry.unsupported = 'Not available on this UEM version.'; $entry.unsupportedDetail = $result.error }
        elseif ($result.error) { $entry.error = $result.error }
        if ($RawSink -and $RawKey) { $RawSink[$RawKey] = @($result.rawItems) }
        $entry
    }

    $inventory = [ordered]@{}

    $inventory.smartGroups = ResourceCategory (Get-OrgGroupSmartGroups -Ctx $Ctx -OrganizationGroupId $og -Compress $compress -MaxPages $MaxPages) -RawKey 'SmartGroups'

    # Accept pinned to version=1 -- CONFIRMED against a live tenant
    # (2026-07-24): /API/mdm/profiles/search only exists as MDM V1 GET (the
    # only other documented variant, V3, is a POST, a different method
    # entirely). Requesting this function's version=2 default against a
    # route with no GET v2 got a 200 with a genuinely empty/mismatched body
    # rather than an error -- the ProfileList-key fix alone wasn't enough
    # without this, which is why a live run still showed 0 real profiles
    # even after that fix landed.
    $inventory.deviceProfiles = ResourceCategory (Get-UemPaginatedData -Ctx $Ctx -BaseUri "/API/mdm/profiles/search?organizationgroupid=$og" -ArrayNodeName 'Profiles' -MaxPages $MaxPages -Compress $compress -Accept 'application/json;version=1') -RawKey 'DeviceProfiles'

    $inventory.applications = ResourceCategory (Get-OrgGroupApps -Ctx $Ctx -OrganizationGroupId $og -Compress $compress) -RawKey 'Applications'

    # Endpoints + Accept=version=1 CONFIRMED (2026-07-24): the API reference
    # only lists MDM V1 GETs for this feature -- /compliancepolicies (no
    # /search suffix, the old first candidate's wrong path never existed) and
    # /compliancepolicy/search (singular). Key CONFIRMED live via Wingman's
    # uem_search_compliance_policies against dbl-uat (200 with a real, if
    # empty, CompliancePolicies array on this tenant).
    $inventory.compliancePolicies = ModernResourceCategory `
        -CandidatePaths @("/API/mdm/compliancepolicies?organizationgroupid=$og", "/API/mdm/compliancepolicy/search?organizationgroupid=$og") `
        -CandidateResultNodeNames @('CompliancePolicies', 'CompliancePolicies') `
        -Accept 'application/json;version=1' -RawKey 'CompliancePolicies'

    $inventory.baselines = ResourceCategory (Get-OrgGroupBaselines -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'Baselines'

    # Result key CONFIRMED as SearchResults, ported from superposition-private's
    # fetchScriptItems -- kept 'Scripts' as a secondary fallback for the second
    # candidate path, which is still an informed guess.
    $inventory.scripts = ModernResourceCategory `
        -CandidatePaths @("/API/mdm/groups/$ogUuid/scripts", "/API/mdm/scripts?organizationGroupUuid=$ogUuid") `
        -CandidateResultNodeNames @('SearchResults', 'Scripts') `
        -RawKey 'Scripts'

    # CONFIRMED endpoint + result key, ported from superposition-private's
    # fetchSensorItems -- the old guesses are kept as a fallback only.
    $inventory.sensors = ModernResourceCategory `
        -CandidatePaths @("/API/mdm/devicesensors/list/$ogUuid", "/API/mdm/groups/$ogUuid/sensors", "/API/mdm/sensors?organizationGroupUuid=$ogUuid") `
        -CandidateResultNodeNames @('result_set', 'Sensors', 'Sensors') `
        -RawKey 'Sensors'

    $inventory.freestyleWorkflows = ModernResourceCategory `
        -CandidatePaths @("/API/mdm/workflows?organization_group_uuid=$ogUuid", "/API/mdm/groups/$ogUuid/workflows") `
        -CandidateResultNodeNames @('Workflows', 'Workflows') `
        -RawKey 'FreestyleWorkflows'

    # Device Updates are not collected: not useful for comparing configuration.

    # Path CONFIRMED (2026-07-24, via the Omnissa UEM API reference): the old
    # candidates (/API/mdm/dropship/...) don't exist -- the real feature
    # lives under System, not MDM: GET /api/system/groups/{uuid}/dropship-provisioning
    # ("Returns dropship provisioning details of given organization group id
    # and its children"). Exact response key is NOT independently verified
    # (no reference implementation to check against) -- generic Results/Items
    # fallbacks in Get-UemModernFeatureData apply on top of these guesses.
    # -ForcePlatform 'apple': Drop Ship Provisioning is Apple Business/School
    # Manager DEP integration -- an Apple-exclusive WS1 feature by design,
    # see this file's 2026-07-27 status note.
    $inventory.dropShipProvisioning = ModernResourceCategory `
        -CandidatePaths @("/api/system/groups/$ogUuid/dropship-provisioning") `
        -CandidateResultNodeNames @('DropShipProvisioning') `
        -Accept 'application/json;version=1' -RawKey 'DropShipProvisioning' -ForcePlatform 'apple'

    # Path CONFIRMED (2026-07-24): the old /API/mdm/peripherals/search never
    # existed -- the real endpoint is GET /api/mdm/peripherals/printers/{organizationGroupID},
    # scoped by a PATH segment, not a query-string organizationgroupid, and
    # named specifically for printers (WS1's "Peripherals" feature is
    # printer/scanner management in practice). Response key not independently
    # verified.
    $inventory.peripherals = ModernResourceCategory `
        -CandidatePaths @("/API/mdm/peripherals/printers/$og") `
        -CandidateResultNodeNames @('Peripherals') `
        -Accept 'application/json;version=1' -RawKey 'Peripherals' -NotFoundIsEmpty

    $inventory.staging = ResourceCategory (Get-OrgGroupStagingBundles -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'Staging'

    $inventory.tunnelConfigurations = ResourceCategory (Get-OrgGroupTunnelConfigurations -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'TunnelConfigurations'

    $inventory.assistRules = ResourceCategory (Get-OrgGroupAssistRules -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'AssistRules'

    $inventory.phasedDeploymentTemplates = ResourceCategory (Get-OrgGroupPhasedDeploymentTemplates -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'PhasedDeploymentTemplates'

    $inventory.windowsPatchPolicies = ResourceCategory (Get-OrgGroupWindowsPatchPolicies -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'WindowsPatchPolicies' -ForcePlatform 'windows'

    # Certificate Authorities replace Certificates: only the CA picklist is
    # documented. UEM-generated CAs are excluded.
    $inventory.certificateAuthorities = ResourceCategory (Get-OrgGroupCertificateAuthorities -Ctx $Ctx -OrganizationGroupUuid $ogUuid -Compress $compress) -RawKey 'CertificateAuthorities'

    # -ForcePlatform 'apple': Books (eBooks) is an Apple-exclusive WS1 feature
    # (iBooks/EPUB distribution via the same VPP purchasing family as
    # vppOrders below) -- see this file's 2026-07-27 status note.
    $inventory.books = ResourceCategory (Get-OrgGroupBooks -Ctx $Ctx -OrganizationGroupId $og -Compress $compress) -RawKey 'Books' -ForcePlatform 'apple'

    # Path CONFIRMED (2026-07-24): the old /API/mam/vpp/orders and
    # /vppapplications paths never existed -- VPP-purchased apps are searched
    # via GET /api/mam/apps/purchased/search, same MAM family as the
    # Applications category's confirmed /api/mam/apps/search (which uses
    # LocationGroupId, not organizationgroupid, as its OG-scope param --
    # mirrored here for consistency within the same API family). Response
    # key not independently verified.
    # -ForcePlatform 'apple': VPP (Volume Purchase Program) is an
    # Apple-exclusive WS1 feature by design, see this file's 2026-07-27
    # status note.
    $inventory.vppOrders = ModernResourceCategory `
        -CandidatePaths @("/api/mam/apps/purchased/search?LocationGroupId=$og") `
        -CandidateResultNodeNames @('Application') `
        -RawKey 'VppOrders' -ForcePlatform 'apple'

    # Path CONFIRMED (2026-07-24): the old /API/mcm/contents/search never
    # existed -- the real managed-content search is GET /api/mcm/awcontents.
    # Query param name and response key not independently verified.
    $inventory.workspaceOneContent = ModernResourceCategory `
        -CandidatePaths @("/api/mcm/awcontents?organizationgroupid=$og") `
        -CandidateResultNodeNames @('Content') `
        -RawKey 'WorkspaceOneContent'

    $inventory
}

# ──────────────────────────── Tree assembly ───────────────────────────────

# Builds the full OG tree rooted at $RootOg. Picks the cheap path (one
# /children call, reconstruct from ParentId) when the root call returns items
# that actually carry a resolvable ParentId; falls back to the recursive
# level-by-level walk (call /children per newly-discovered node) otherwise —
# exactly the fork the reference script this is based on flags as unverified.
# Either path is depth/fanout/total-node capped and memoized by Id to guard
# cyclic or duplicate parent links; caps degrade (mark truncated = $true on
# the affected node) rather than throwing, so a huge tenant doesn't fail the
# whole probe run. Resource inventory is attached to every node reached
# within the caps.
function Get-OrganizationGroupTree {
    param(
        [Parameter(Mandatory)] [pscustomobject] $Ctx,
        [Parameter(Mandatory)] [pscustomobject] $RootOg,
        [int] $MaxDepth = 6,
        [int] $MaxChildrenPerNode = 300,
        [int] $MaxTotalNodes = 2000
    )

    # Hashtable, not a plain int — nested functions below mutate $state.totalNodes
    # by index-assignment on the object $state refers to, which works correctly
    # across PowerShell's nested-function scope boundaries. A plain int would
    # need `$script:`, which would leak state across repeated calls in the same
    # session/process (e.g. across Pester `It` blocks) instead of resetting
    # fresh on every invocation of this function.
    $state = @{ totalNodes = 1 }  # root counts as node 1
    $seen = @{}  # Id -> $true, guards cycles/dupes across both code paths
    $seen[$RootOg.Id] = $true

    function New-TreeNode([pscustomobject] $OgNode, [switch] $IsRoot) {
        # -IsRoot (added 2026-07-24) captures this node's raw, pre-compression
        # category items into $Ctx.Metadata['RawBlueprintData'] as a side
        # effect -- ONLY for the root, since ExtractBlueprint.ps1 (full
        # blueprint export) and DeviceFacts.ps1 (a few filtered health checks)
        # only ever operate on the root OG. That lets both reuse this single
        # fetch pass instead of re-querying WS1 for data already in memory;
        # see Common.ps1's Get-CachedRawItems for the read side. Child nodes
        # pass no RawSink, so they pay zero extra cost for a cache nobody
        # downstream needs.
        # Plain @{}, not [ordered]@{} -- Get-OrgGroupResourceInventory's
        # -RawSink param is typed [hashtable], and binding an OrderedDictionary
        # to it silently converts/copies rather than passing the same
        # reference through, so mutations inside that function would never be
        # visible back here. Order doesn't matter for this scratch structure
        # anyway; it's copied key-by-key into an [ordered]@{} below.
        $rawSink = if ($IsRoot) { @{} } else { $null }
        $inv = Get-OrgGroupResourceInventory -Ctx $Ctx -OrganizationGroupId $OgNode.Id -OrganizationGroupUuid $OgNode.Uuid -RawSink $rawSink
        if ($IsRoot -and $RootOg.GroupId) {
            if (-not $Ctx.Metadata.ContainsKey('RawBlueprintData')) { $Ctx.Metadata['RawBlueprintData'] = [ordered]@{} }
            if (-not $Ctx.Metadata['RawBlueprintData'].Contains($RootOg.GroupId)) {
                $Ctx.Metadata['RawBlueprintData'][$RootOg.GroupId] = [ordered]@{ OrganizationGroup = $RootOg }
            }
            foreach ($key in $rawSink.Keys) {
                $Ctx.Metadata['RawBlueprintData'][$RootOg.GroupId][$key] = $rawSink[$key]
            }
        }
        # Prefer the free ride off the already-fetched /children record when
        # it carries these fields (some tenants do) -- only fall back to a
        # dedicated call per stat when it doesn't. A live tenant run
        # (2026-07-24) showed /children can omit Users/Admins/Devices
        # entirely despite this file's earlier "confirmed, no extra call"
        # comment, so that assumption alone left every node's stats $null.
        # Still $null (not 0) when even the fallback call fails/finds
        # nothing -- distinct from a confirmed-zero count.
        $users = Get-PropOrNull $OgNode 'Users'
        if ($null -eq $users) { $users = Get-OrgGroupUserCount -Ctx $Ctx -OrganizationGroupId $OgNode.Id }
        $admins = Get-PropOrNull $OgNode 'Admins'
        if ($null -eq $admins) { $admins = Get-OrgGroupAdminCount -Ctx $Ctx -OrganizationGroupId $OgNode.Id }
        $devices = Get-PropOrNull $OgNode 'Devices'
        if ($null -eq $devices) { $devices = Get-OrgGroupDeviceCount -Ctx $Ctx -OrganizationGroupId $OgNode.Id }
        # $devices now computed BEFORE $platforms (reordered 2026-07-27) so
        # this can skip the platform-count calls entirely once the total is a
        # CONFIRMED zero (not $null/unknown -- an OG whose own total is still
        # unresolved still gets a real platform query). Live-tenant finding
        # (dbl-uat, OG 2324 "Wingman", a Container with 0 users/admins/devices
        # confirmed via /children): Get-OrgGroupPlatformCounts's own
        # /devices/search?...&platform=X call returned a NONZERO count
        # (Windows: 5) for this same OG in an existing probe output, directly
        # contradicting its own confirmed-zero total -- a genuine cross-
        # endpoint inconsistency in WS1 itself (repro'd live via Wingman:
        # /devices/search returns a malformed/empty body, not a clean
        # {"Total":0}, for an OG+filter combination that matches nothing,
        # which two different call sites can apparently observe at
        # inconsistent moments). A platform breakdown that contradicts the
        # OG's own already-confirmed device total is never useful to show
        # regardless of which endpoint is momentarily wrong, so once devices
        # is confirmed 0 there is nothing to break down and the three extra
        # HTTP calls are skipped outright -- both a correctness fix (no more
        # contradictory pill) and a cost win (a tenant with many empty
        # Container OGs stops paying for platform queries that can only ever
        # come back empty).
        $platforms = if ($devices -eq 0) { [ordered]@{} } else { Get-OrgGroupPlatformCounts -Ctx $Ctx -OrganizationGroupId $OgNode.Id }
        $stats = [ordered]@{
            users     = $users
            admins    = $admins
            devices   = $devices
            platforms = $platforms
        }
        [ordered]@{
            name              = $OgNode.Name
            groupId           = $OgNode.GroupId
            id                = $OgNode.Id
            uuid              = $OgNode.Uuid
            locationGroupType = $OgNode.LocationGroupType
            stats             = $stats
            resources         = $inv
            children          = @()
            truncated         = $false
        }
    }

    $rootResult = Get-ChildOrganizationGroups -Ctx $Ctx -ParentId $RootOg.Id
    $rootFlatRaw = if ($rootResult.ok) { @($rootResult.items) } else { @() }
    $rootFlatNodes = @($rootFlatRaw | ForEach-Object { ConvertTo-OrgGroupNode $_ })

    # The root itself is normally present in this same flattened response
    # (CONFIRMED 2026-07-23) -- use that record for the root's own
    # Users/Admins/Devices instead of $RootOg, which comes from a different
    # resolution path (Common.ps1's Resolve-OrganizationGroup) that doesn't
    # carry those fields. Falls back to $RootOg (no stats) if a tenant's
    # /children response only ever returns descendants, never self.
    $rootSelfNode = $rootFlatNodes | Where-Object { $_.Id -eq $RootOg.Id } | Select-Object -First 1
    $rootOgNode = if ($null -ne $rootSelfNode) { $rootSelfNode } else { $RootOg }
    $root = New-TreeNode -OgNode $rootOgNode -IsRoot

    $rootChildrenNodes = @($rootFlatNodes | Where-Object { $_.Id -ne $RootOg.Id })
    $hasResolvableParents = @($rootChildrenNodes | Where-Object { $null -ne $_.ParentId }).Count -gt 0

    if ($hasResolvableParents) {
        # Cheap path: one call already returned the full flattened descendant
        # set. Reconstruct the tree by grouping children under their ParentId.
        $byParent = @{}
        foreach ($node in $rootChildrenNodes) {
            if ($seen.ContainsKey($node.Id)) { continue }  # dedupe/cycle guard
            $seen[$node.Id] = $true
            if (-not $byParent.ContainsKey($node.ParentId)) { $byParent[$node.ParentId] = [System.Collections.Generic.List[object]]::new() }
            $byParent[$node.ParentId].Add($node)
        }

        function Build-FromFlatList([pscustomobject] $TreeNode, [int] $Depth) {
            if ($Depth -ge $MaxDepth) { $TreeNode.truncated = $true; return }
            $kids = if ($byParent.ContainsKey($TreeNode.id)) { $byParent[$TreeNode.id] } else { @() }
            if (@($kids).Count -gt $MaxChildrenPerNode) {
                $TreeNode.truncated = $true
                $kids = @($kids | Select-Object -First $MaxChildrenPerNode)
            }
            foreach ($childOg in $kids) {
                if ($state.totalNodes -ge $MaxTotalNodes) { $TreeNode.truncated = $true; break }
                $state.totalNodes++
                $childTreeNode = New-TreeNode -OgNode $childOg
                Build-FromFlatList -TreeNode $childTreeNode -Depth ($Depth + 1)
                $TreeNode.children += $childTreeNode
            }
        }
        Build-FromFlatList -TreeNode $root -Depth 0
    } else {
        # Fallback path: no usable parent-pointer field on the returned items —
        # walk level by level, calling /children on each newly-discovered node.
        function Build-Recursive([pscustomobject] $TreeNode, [pscustomobject] $OgNode, [int] $Depth) {
            if ($Depth -ge $MaxDepth) { $TreeNode.truncated = $true; return }
            $result = Get-ChildOrganizationGroups -Ctx $Ctx -ParentId $OgNode.Id
            if (-not $result.ok) { return }
            $childNodes = @($result.items | ForEach-Object { ConvertTo-OrgGroupNode $_ } | Where-Object { $_.Id -ne $OgNode.Id -and -not $seen.ContainsKey($_.Id) })
            if (@($childNodes).Count -gt $MaxChildrenPerNode) {
                $TreeNode.truncated = $true
                $childNodes = @($childNodes | Select-Object -First $MaxChildrenPerNode)
            }
            foreach ($childOg in $childNodes) {
                if ($state.totalNodes -ge $MaxTotalNodes) { $TreeNode.truncated = $true; break }
                $seen[$childOg.Id] = $true
                $state.totalNodes++
                $childTreeNode = New-TreeNode -OgNode $childOg
                Build-Recursive -TreeNode $childTreeNode -OgNode $childOg -Depth ($Depth + 1)
                $TreeNode.children += $childTreeNode
            }
        }
        Build-Recursive -TreeNode $root -OgNode $RootOg -Depth 0
    }

    [pscustomobject]$root
}
