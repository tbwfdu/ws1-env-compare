Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

function Invoke-BlueprintExtractionProbes {
    param([Parameter(Mandatory)] [pscustomobject] $Ctx)

    if (-not $Ctx.Org) { 
        throw "Organization Group not resolved — call Resolve-OrganizationGroup before running blueprint collection." 
    }
    
    $og        = [string]$Ctx.Org.Id
    $ogUuid    = [string]$Ctx.Org.Uuid
    $ogGroupId = [string]$Ctx.Org.GroupId

    if (-not $Ctx.Metadata.ContainsKey('RawBlueprintData')) {
        $Ctx.Metadata['RawBlueprintData'] = [ordered]@{}
    }

    # Non-destructive (changed 2026-07-24): OrgTopology.ps1's root-node tree
    # walk runs before this function and may have already stashed raw
    # category items here (SmartGroups, Scripts, ...) -- this used to
    # unconditionally overwrite the whole entry with just OrganizationGroup,
    # wiping that out before any category below got a chance to check for it.
    if (-not $Ctx.Metadata['RawBlueprintData'].Contains($ogGroupId)) {
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId] = [ordered]@{ OrganizationGroup = $Ctx.Org }
    } else {
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId]['OrganizationGroup'] = $Ctx.Org
    }

    # Certificates are replaced by Certificate Authorities (14). See the
    # endpoint-fix note in OrgTopology.ps1.
    $CategoryMap = [ordered]@{
        "Extract-SmartGroups-$ogGroupId"  = 'Blueprint Current Config - 01. Smart Groups'
        "Extract-Profiles-$ogGroupId"     = 'Blueprint Current Config - 02. Device Profiles'
        "Extract-Applications-$ogGroupId" = 'Blueprint Current Config - 03. Applications'
        "Extract-Compliance-$ogGroupId"   = 'Blueprint Current Config - 04. Compliance Policies'
        "Extract-Baselines-$ogGroupId"    = 'Blueprint Current Config - 05. Baselines'
        "Extract-Tunnel-$ogGroupId"       = 'Blueprint Current Config - 06. Tunnel Configurations'
        "Extract-Scripts-$ogGroupId"      = 'Blueprint Current Config - 07. Scripts'
        "Extract-Sensors-$ogGroupId"      = 'Blueprint Current Config - 08. Sensors'
        "Extract-Workflows-$ogGroupId"    = 'Blueprint Current Config - 09. Freestyle Workflows'
        "Extract-DropShip-$ogGroupId"     = 'Blueprint Current Config - 11. Drop Ship Provisioning'
        "Extract-Peripherals-$ogGroupId"  = 'Blueprint Current Config - 12. Peripherals'
        "Extract-Staging-$ogGroupId"      = 'Blueprint Current Config - 13. Staging'
        "Extract-CertAuthorities-$ogGroupId" = 'Blueprint Current Config - 14. Certificate Authorities'
        "Extract-Books-$ogGroupId"        = 'Blueprint Current Config - 15. Books'
        "Extract-VppOrders-$ogGroupId"    = 'Blueprint Current Config - 16. VPP Orders'
        "Extract-Content-$ogGroupId"      = 'Blueprint Current Config - 17. WS1 Content'
        "Extract-WindowsPatches-$ogGroupId" = 'Blueprint Current Config - 18. Windows Patch Policies'
        "Extract-PhasedDeployments-$ogGroupId" = 'Blueprint Current Config - 19. Phased Deployment Templates'
        "Extract-Assist-$ogGroupId"       = 'Blueprint Current Config - 20. Workspace ONE Assist'
    }

    foreach ($Id in $CategoryMap.Keys) {
        if (-not $Ctx.Metadata.ContainsKey($Id)) {
            $Ctx.Metadata[$Id] = [pscustomobject]@{ category = $CategoryMap[$Id] }
        } else {
            $Ctx.Metadata[$Id] | Add-Member -MemberType NoteProperty -Name 'category' -Value $CategoryMap[$Id] -Force
        }
    }

    if ($Ctx.Tui) {
        $Ctx.Tui.Total += $CategoryMap.Count
    }

    # ── 1. Smart Groups ───────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-SmartGroups-$ogGroupId" -Stage 'health' -Body {
        # Reuses OrgTopology.ps1's already-fetched raw items when present
        # (added 2026-07-24 to stop re-querying WS1 for the same root-OG data
        # this run already has in memory -- see Common.ps1's
        # Get-CachedRawItems) instead of always re-fetching independently.
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'SmartGroups'
        # Accept pinned to version=1 -- CONFIRMED (2026-07-24, same finding as
        # OrgTopology.ps1's Get-OrgGroupSmartGroups): /API/mdm/smartgroups/search
        # only returns real data under version=1; this helper's version=2
        # default got a 200 with an empty/mismatched body.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemPaginatedDataHelper -Ctx $Ctx -BaseUri "/API/mdm/smartgroups/search?organizationgroupid=$og" -ArrayNodeName "SmartGroups" -Accept 'application/json;version=1'
        }
        # @(): an if-expression unrolls a one-item list into a bare object, which
        # the snapshot would save as an object instead of a one-item list.
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].SmartGroups = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-SmartGroups-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 2. Device Profiles ────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Profiles-$ogGroupId" -Stage 'health' -Body {
        # Reuses the cached search-list rows (see #1's comment) as the input
        # to the per-profile detail fetch below -- that detail fetch itself
        # always still runs; only the initial LIST step is shared, since
        # OrgTopology.ps1 never needs per-profile detail (its hover-card
        # summary only wants name+id).
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'DeviceProfiles'
        # Accept pinned to version=1 -- CONFIRMED (2026-07-24): /API/mdm/profiles/search
        # only exists as MDM V1 GET (the only other documented variant, V3, is
        # a POST). See OrgTopology.ps1's Get-OrgGroupResourceInventory for the
        # same fix/finding -- requesting version=2 got a 200 with an empty/
        # mismatched body rather than an error.
        $allProfiles = if ($null -ne $cached) { $cached } else {
            Get-UemPaginatedDataHelper -Ctx $Ctx -BaseUri "/API/mdm/profiles/search?organizationgroupid=$og" -ArrayNodeName "Profiles" -Accept 'application/json;version=1'
        }
        $detailedProfiles = @()
        if ($allProfiles) {
            foreach ($p in $allProfiles) {
                $targetId = if ($null -ne $p.ProfileId) { $p.ProfileId } elseif ($null -ne $p.Id.Value) { $p.Id.Value } else { $p.Id }
                if ($targetId) {
                    try {
                        $d = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mdm/profiles/$targetId"
                        if ($d) { $detailedProfiles += $d } else { $detailedProfiles += $p }
                    } catch { $detailedProfiles += $p }
                }
            }
        }
        # Overwrites the cached search-list rows with the richer per-profile
        # detail results -- this key ends up holding MORE than what was
        # cached, which is correct: nothing downstream reads this key again
        # this run, and it matches what this category has always returned.
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].DeviceProfiles = @($detailedProfiles)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Profiles-$ogGroupId" -Status 'Pass' -Value "$($detailedProfiles.Count) profiles resolved ($ogGroupId)"
    }

    # ── 3. Applications ───────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Applications-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Applications'
        # Query shape CONFIRMED against a live tenant (2026-07-24, via
        # Wingman), ported from OrgTopology.ps1's Get-OrgGroupApps:
        # /API/mam/apps/search scopes by `LocationGroupId`, not
        # `organizationgroupid` (the old query's param), and requires an
        # explicit `platform` filter per call -- the old query, requesting
        # neither, got a 200 with an empty/mismatched body rather than an
        # error. Calls Invoke-Ws1Uem directly (single pagesize=500 request,
        # no `page=` param) rather than routing through
        # Get-UemPaginatedDataHelper -- that helper always appends an
        # explicit `page=0`, which this same endpoint silently returns zero
        # rows for; Get-OrgGroupApps's own single-call, no-`page`-param shape
        # is the one CONFIRMED to work. Keeps full raw item detail (no
        # {name,id} compression) since this feeds the full blueprint export,
        # not the topology hover-card summary.
        $data =
            if ($null -ne $cached) { $cached }
            else {
                $fetched = [System.Collections.Generic.List[object]]::new()
                foreach ($platform in @('WinRT', 'AppleOsX')) {
                    try {
                        $r = Invoke-Ws1Uem -Ctx $Ctx -Path "/API/mam/apps/search?IncludeAppsFromParentOgs=false&LocationGroupId=$og&platform=$platform&pagesize=500"
                    } catch { continue }
                    if ($null -eq $r) { continue }
                    $rows = Get-PropOrNull $r 'applications'
                    if ($null -eq $rows) { $rows = Get-PropOrNull $r 'Application' }
                    if ($null -eq $rows) { $rows = Get-PropOrNull $r 'Applications' }
                    foreach ($row in @($rows)) { $fetched.Add($row) }
                }
                @($fetched)
            }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Applications = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Applications-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 4. Compliance Policies ────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Compliance-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'CompliancePolicies'
        # Endpoints + Accept=version=1 CONFIRMED (2026-07-24) -- see
        # OrgTopology.ps1's Get-OrgGroupResourceInventory for the same
        # fix/finding: the old first path (/search suffix) never existed;
        # the API reference only lists MDM V1 GETs for this feature.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Compliance Policies" -NodeName "CompliancePolicies" -PathsToTry @(
                "/API/mdm/compliancepolicies?organizationgroupid=$og",
                "/API/mdm/compliancepolicy/search?organizationgroupid=$og"
            ) -Accept 'application/json;version=1'
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].CompliancePolicies = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Compliance-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 5. Baselines ──────────────────────────────────────────────────────
    # GET /API/mdm/groups/{ogUuid}/baselines -- see the endpoint-fix note in
    # OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Baselines-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Baselines'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupBaselines -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Baselines = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Baselines-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 6. Tunnel Configurations ──────────────────────────────────────────
    # See the endpoint-fix note in OrgTopology.ps1 for the four paths.
    $tunnelParts = @(
        @{ Id = 'Tunnel';         Raw = 'TunnelConfigurations'; Fetch = 'Get-OrgGroupTunnelConfigurations' }
    )
    foreach ($part in $tunnelParts) {
        Invoke-SafeProbe -Ctx $Ctx -Id "Extract-$($part.Id)-$ogGroupId" -Stage 'health' -Body {
            $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category $part.Raw
            $data = if ($null -ne $cached) { $cached } else {
                $r = & $part.Fetch -Ctx $Ctx -OrganizationGroupUuid $ogUuid
                if ($r.error) { throw $r.error }
                @($r.rawItems)
            }
            $Ctx.Metadata['RawBlueprintData'][$ogGroupId][$part.Raw] = @($data)
            Add-HealthResult -Ctx $Ctx -Id "Extract-$($part.Id)-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
        }
    }

    # ── 7. Scripts ────────────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Scripts-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Scripts'
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Scripts" -NodeName "Scripts" -PathsToTry @(
                "/API/mdm/groups/$ogUuid/scripts",
                "/API/mdm/scripts?organizationGroupUuid=$ogUuid"
            )
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Scripts = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Scripts-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 8. Sensors ────────────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Sensors-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Sensors'
        # /api/mdm/devicesensors/list/{uuid} CONFIRMED against a live tenant
        # (2026-07-24, via Wingman) -- the two paths this used to try alone
        # were an unconfirmed guess that never matched a real tenant; kept as
        # fallbacks only now that the real endpoint leads.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Sensors" -NodeName "Sensors" -PathsToTry @(
                "/api/mdm/devicesensors/list/$ogUuid",
                "/API/mdm/groups/$ogUuid/sensors",
                "/API/mdm/sensors?organizationGroupUuid=$ogUuid"
            )
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Sensors = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Sensors-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 9. Freestyle Workflows ────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Workflows-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'FreestyleWorkflows'
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Freestyle Workflows" -NodeName "Workflows" -PathsToTry @(
                "/API/mdm/workflows?organization_group_uuid=$ogUuid",
                "/API/mdm/groups/$ogUuid/workflows"
            )
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].FreestyleWorkflows = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Workflows-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 11. Drop Ship Provisioning ────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-DropShip-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'DropShipProvisioning'
        # Path CONFIRMED (2026-07-24, via the Omnissa UEM API reference) --
        # see OrgTopology.ps1's Get-OrgGroupResourceInventory for the same
        # fix/finding: the old candidates never existed, the real feature
        # lives under /api/system/groups/{uuid}/dropship-provisioning.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Drop Ship" -NodeName "DropShipProvisioning" -PathsToTry @(
                "/api/system/groups/$ogUuid/dropship-provisioning"
            ) -Accept 'application/json;version=1'
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].DropShipProvisioning = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-DropShip-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 12. Peripherals ───────────────────────────────────────────────────
    # A 404 from this documented endpoint means no printers are configured;
    # Get-UemModernFeatureHelper already returns an empty list for it.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Peripherals-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Peripherals'
        # Path CONFIRMED (2026-07-24) -- see OrgTopology.ps1's
        # Get-OrgGroupResourceInventory for the same fix/finding: the old
        # /API/mdm/peripherals/search never existed; the real endpoint scopes
        # by a PATH segment, not a query-string organizationgroupid.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "Peripherals" -NodeName "Peripherals" -PathsToTry @(
                "/API/mdm/peripherals/printers/$og"
            ) -Accept 'application/json;version=1'
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Peripherals = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Peripherals-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 13. Staging ───────────────────────────────────────────────────────
    # Staging bundles: GET /api/mdm/product-components/staging-bundles/search
    # -- see the endpoint-fix note in OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Staging-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Staging'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupStagingBundles -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Staging = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Staging-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 14. Certificate Authorities ───────────────────────────────────────
    # The CA picklist, excluding UEM-generated CAs -- see the endpoint-fix
    # note in OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-CertAuthorities-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'CertificateAuthorities'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupCertificateAuthorities -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].CertificateAuthorities = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-CertAuthorities-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 15. Books ─────────────────────────────────────────────────────────
    # Books come from GET /api/mam/apps/search with a book type filter -- see
    # the endpoint-fix note in OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Books-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'Books'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupBooks -Ctx $Ctx -OrganizationGroupId $og
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].Books = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Books-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 16. VPP Orders ────────────────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-VppOrders-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'VppOrders'
        # Path CONFIRMED (2026-07-24) -- see OrgTopology.ps1's
        # Get-OrgGroupResourceInventory for the same fix/finding: the old
        # /API/mam/vpp/... paths never existed; VPP-purchased apps are
        # searched via the same MAM family as Applications' apps/search.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemModernFeatureHelper -Ctx $Ctx -FeatureName "VPP Orders" -NodeName "Application" -PathsToTry @(
                "/api/mam/apps/purchased/search?LocationGroupId=$og"
            )
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].VppOrders = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-VppOrders-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 17. Workspace ONE Content ─────────────────────────────────────────
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Content-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'WorkspaceOneContent'
        # Path CONFIRMED (2026-07-24) -- see OrgTopology.ps1's
        # Get-OrgGroupResourceInventory for the same fix/finding: the old
        # /API/mcm/contents/search never existed; the real managed-content
        # search is /api/mcm/awcontents.
        $data = if ($null -ne $cached) { $cached } else {
            Get-UemPaginatedDataHelper -Ctx $Ctx -BaseUri "/api/mcm/awcontents?organizationgroupid=$og" -ArrayNodeName "Content"
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].WorkspaceOneContent = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Content-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 18. Windows Patch Policies ────────────────────────────────────────
    # POST /API/mdm/targeted-system-updates/search (a read-only search) --
    # see the endpoint-fix note in OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-WindowsPatches-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'WindowsPatchPolicies'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupWindowsPatchPolicies -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].WindowsPatchPolicies = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-WindowsPatches-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 19. Phased Deployment Templates ───────────────────────────────────
    # GET /API/mdm/groups/{ogUuid}/phased-deployments/templates/search -- see
    # the endpoint-fix note in OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-PhasedDeployments-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'PhasedDeploymentTemplates'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupPhasedDeploymentTemplates -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].PhasedDeploymentTemplates = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-PhasedDeployments-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }

    # ── 20. Workspace ONE Assist ──────────────────────────────────────────
    # Default Assist permission rules -- see the endpoint-fix note in
    # OrgTopology.ps1.
    Invoke-SafeProbe -Ctx $Ctx -Id "Extract-Assist-$ogGroupId" -Stage 'health' -Body {
        $cached = Get-CachedRawItems -Ctx $Ctx -OgGroupId $ogGroupId -Category 'AssistRules'
        $data = if ($null -ne $cached) { $cached } else {
            $r = Get-OrgGroupAssistRules -Ctx $Ctx -OrganizationGroupUuid $ogUuid
            if ($r.error) { throw $r.error }
            @($r.rawItems)
        }
        $Ctx.Metadata['RawBlueprintData'][$ogGroupId].AssistRules = @($data)
        Add-HealthResult -Ctx $Ctx -Id "Extract-Assist-$ogGroupId" -Status 'Pass' -Value "$($data.Count) items ($ogGroupId)"
    }
}

# ──────────────────────────── ADAPTED CORE HELPERS ────────────────────────────

function Get-UemPaginatedDataHelper {
    param([pscustomobject]$Ctx, [string]$BaseUri, [string]$ArrayNodeName, [int]$PageSize = 500, [string]$Accept = 'application/json;version=2')
    $Page = 0; $AllResults = @(); $MaxPages = 50
    while ($Page -lt $MaxPages) {
        $Separator = if ($BaseUri -match "\?") { "&" } else { "?" }
        $RequestUrl = "${BaseUri}${Separator}page=$Page&pagesize=$PageSize"

        $Res = try { Invoke-Ws1Uem -Ctx $Ctx -Path $RequestUrl -Accept $Accept } catch { return $AllResults }
        if ($null -eq $Res) { break }
        
        $DataNode = $null
        if (-not [string]::IsNullOrEmpty($ArrayNodeName) -and $null -ne $Res.$ArrayNodeName) { $DataNode = $Res.$ArrayNodeName }
        elseif ($null -ne $Res.Results) { $DataNode = $Res.Results }
        elseif ($null -ne $Res.Items) { $DataNode = $Res.Items }
        # ProfileList CONFIRMED against a live tenant (2026-07-24, via Wingman):
        # /API/mdm/profiles/search wraps rows under `ProfileList`, not the
        # `Profiles` this helper's Extract-Profiles caller passes as
        # ArrayNodeName -- see OrgTopology.ps1's Get-UemPaginatedData for the
        # same fix and finding.
        elseif ($null -ne $Res.ProfileList) { $DataNode = $Res.ProfileList }
        elseif ($Res -is [array]) { $DataNode = $Res }
        
        if ($null -eq $DataNode) { break }
        $DataArray = @($DataNode)
        
        # Guard against zero-length or duplicated responses causing infinite loops
        if ($DataArray.Count -eq 0) { break }
        
        $AllResults += $DataArray
        if ($DataArray.Count -lt $PageSize) { break }
        $Page++
    }
    return $AllResults
}

function Get-UemModernFeatureHelper {
    param([pscustomobject]$Ctx, [string]$FeatureName, [string]$NodeName, [string[]]$PathsToTry, [string]$Accept = 'application/json;version=2')
    foreach ($Path in $PathsToTry) {
        try {
            $Separator = if ($Path -match "\?") { "&" } else { "?" }
            $TestPath = "$Path$($Separator)page=0&pagesize=500"
            $Res = Invoke-Ws1Uem -Ctx $Ctx -Path $TestPath -Accept $Accept
            
            if ($null -ne $Res) {
                $AllData = @()
                # SearchResults/result_set CONFIRMED against a live tenant
                # (2026-07-24, via Wingman) as the real keys for the Scripts
                # and Sensors endpoints this helper serves -- the NodeName
                # each caller below passes ("Scripts"/"Sensors") never
                # actually matches either response, so without this fallback
                # every call fell through to `else { @($Res) }` and wrapped
                # the whole raw response as a single mislabeled "item" rather
                # than the real array. See OrgTopology.ps1's
                # Get-UemModernFeatureData for the same fix and finding.
                $Data = if ($null -ne $NodeName -and $null -ne $Res.$NodeName) { $Res.$NodeName }
                        elseif ($null -ne $Res.Results) { $Res.Results }
                        elseif ($null -ne $Res.Items) { $Res.Items }
                        elseif ($null -ne $Res.SearchResults) { $Res.SearchResults }
                        elseif ($null -ne $Res.result_set) { $Res.result_set }
                        elseif ($Res -is [array]) { $Res }
                        else { @($Res) }
                if ($Data) { $AllData += $Data }
                return $AllData
            }
        } catch {}
    }
    return @()
}