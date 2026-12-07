# WS1 Environment Compare

Compares the **configuration** of two or more Workspace ONE UEM environments
and writes one self-contained HTML page showing where they differ: resources
setting by setting, and the Org Group hierarchy.

It reuses the configuration-extraction parts of the **WS1 Brownfield Probe**
from blueprint-engine (`customer-probe/`): UEM authentication, Org Group
lookup, the Org Group hierarchy walk and the blueprint
extraction. It does not run health checks, device facts or network tests. The
page uses the look of the blueprint-engine console (Prism colours, Outfit font,
console badges, cards and tables). It works offline; the Outfit font loads from
Google Fonts when online and falls back to the system font otherwise.

![The Overview tab: 89 percent of resources identical across Prod, UAT and Dev, with the differences counted by category](docs/screenshots/001-overview.png)

## Requirements

- PowerShell 7.0+ (Windows, macOS or Linux).
- For each environment: a UEM API client with read-only access, either
  OAuth (preferred) or Basic auth with a tenant API key.

## Install

There is no installer: the tool is one PowerShell script plus its `lib` folder.

1. Install PowerShell 7 or later if you do not have it.
   - Windows: `winget install --id Microsoft.PowerShell`
   - macOS: `brew install --cask powershell`
   - Linux: see Microsoft's PowerShell install guide for your distribution.
2. Download or clone this repository and keep `Compare-WS1Environments.ps1` next to the `lib` and `probe` folders.
3. Try it without any tenant: open `samples/sample-report.html` in a browser to see a finished report built from synthetic data.
4. When you are ready to compare your own environments, create one config file per environment (next section) and run the command under Usage.

## Config file

One file per environment, holding only what collection needs. See
[`ws1-compare.config.example.json`](ws1-compare.config.example.json):

```json
{
  "apiUrl": "https://asXXXX.awmdm.com",
  "groupId": "customercorp",
  "auth": {
    "mode": "oauth",
    "oauth": {
      "tokenUrl": "https://na.uemauth.workspaceone.com/connect/token",
      "clientId": "REPLACE_WITH_CLIENT_ID",
      "clientSecret": "REPLACE_WITH_CLIENT_SECRET"
    }
  },
  "options": {
    "includeChildOgs": true,
    "httpTimeoutSeconds": 60
  }
}
```

| Setting | Required | Meaning |
|---|---|---|
| `apiUrl` | Yes | UEM REST API host (the `as…` host, not the console `cn…` host). |
| `groupId` | Yes | The unique Group ID string from *UEM Console > Groups & Settings*, not the display name. |
| `auth.mode` | Yes | `oauth` or `basic`. |
| `auth.oauth.tokenUrl` / `clientId` / `clientSecret` | For OAuth | Token URL for your region: `na`, `eu` or `apac` `.uemauth.workspaceone.com/connect/token`. |
| `auth.basic.username` / `password` / `tenantCode` | For Basic | Admin user and the tenant's REST API key. |
| `options.includeChildOgs` | No (default `true`) | Walk child Org Groups for the Org Groups tab. |
| `options.httpTimeoutSeconds` | No (default `60`) | Per-request timeout. |
| `options.maxOrgGroupDepth` / `maxChildOrgGroups` / `maxTotalOrgGroupNodes` | No (6 / 300 / 2000) | Limits for very large hierarchies. |

A full WS1 Brownfield Probe config is also accepted; only the fields above
are read from it.

Config files hold credentials. Keep them out of source control and shared
folders.

## Usage

```powershell
# Collect each environment, then compare. "Label=" is optional.
pwsh ./Compare-WS1Environments.ps1 -Environment 'Prod=./prod.config.json','UAT=./uat.config.json'

# Compare snapshots saved by an earlier run (no tenant calls).
pwsh ./Compare-WS1Environments.ps1 -Environment 'Prod=./ws1-env-compare-runs/<run>/Prod.snapshot.json','UAT=./uat.config.json'
```

| Parameter | Purpose |
|---|---|
| `-Environment` | Two or more config, snapshot or probe output files, optionally `Label=path`. Without a label, the Org Group name is used. |
| `-OutputPath` | Report file. Default `./ws1-env-compare-<timestamp>.html`. |
| `-WorkDir` | Where each environment's snapshot is saved. Default `./ws1-env-compare-runs/<timestamp>/`. |
| `-Title` | Page title. |
| `-KeepPersonalData` | Keep email addresses and the runner's user name (redacted by default). |
| `-AcceptEula` | Accept the Omnissa Flings License Agreement without the YES/NO prompt, for unattended runs. The agreement is still printed. |
| `-Quiet` | Only print errors. |

## License

The code in this repository is released under the MIT License (see
[`LICENSE`](LICENSE)), except the files in the `probe/` folder, which are part
of the WS1 Brownfield Probe and are covered by the Omnissa Flings License
Agreement ([`probe/OMNISSA_FLINGS_LICENSE.txt`](probe/OMNISSA_FLINGS_LICENSE.txt)).

The collector is built on the WS1 Brownfield Probe, an Omnissa Fling, so the
**Omnissa Flings License Agreement is shown every time the script starts**,
before any file is read or tenant is contacted. An earlier acceptance never
skips it.

- **Interactive run:** the agreement is shown a page at a time (Enter for the
  next page, `A` for the rest). Type `YES` to accept or `NO` to decline; any
  other answer asks again. Declining exits with code 1.
- **Unattended run** (scheduled task, CI, input redirected): pass
  `-AcceptEula`. The full agreement is printed in one go and the run
  continues. Passing it means you accept the agreement.
- **Unattended without `-AcceptEula`:** the agreement is printed and the run
  stops with code 1, before anything else happens.

Each acceptance is recorded (time, license version, and whether it came from
the prompt or `-AcceptEula`) in `eula-acceptance.json` under
`~/.config/ws1-probe/` on macOS and Linux, or `%APPDATA%\ws1-probe\` on
Windows. That's the same file the probe uses. It records the last acceptance
only; it doesn't stop the agreement being shown.

## Screenshots

These screenshots use the synthetic sample report (`samples/sample-report.html`), not a real tenant.

**Settings differ, by category.** Device Profiles has one profile whose settings differ and one that is missing in UAT.

![Configuration tab filtered to differences, showing Device Profiles](docs/screenshots/002-configuration-settings-differ.png)

**One resource, setting by setting.** `General.AllowRemoval` is Always in Prod and Dev, and WithAuthorization in UAT.

![A Passcode profile expanded to show the one setting that differs](docs/screenshots/003-resource-detail.png)

**Not in every environment.** The Smart Group UAT Pilot Devices exists only in UAT.

![Smart Groups filtered to differences, showing a group present in only one environment](docs/screenshots/004-not-in-every-environment.png)

**Org Groups side by side.** Japan exists in Prod and Dev but not in UAT.

![Org Groups tab comparing the hierarchies of the three environments](docs/screenshots/005-org-groups.png)

## Collection

Each environment is collected in turn, showing the item count for each
category, or why a category couldn't be read. If one environment fails
(wrong credentials, Org Group not found), its error is printed and the others
carry on; at least two must succeed.

**No permission (401 or 403)** means the admin role behind the API client
can't read that area. Add the missing read permissions to the role in
*UEM Console > Accounts > Administrators > Roles*, then collect again.

A category for a feature that isn't licensed on a tenant (for example
Workspace ONE Assist) collects as 0 configured: the API doesn't say whether
a feature is licensed, so the page can't tell the difference.

When a call succeeds but returns nothing, the collector also tries the other
API version: UEM can answer an endpoint called with the wrong version with
an empty list instead of an error.

## What the page shows

Environments are compared as peers; none of them is treated as the reference.
Every resource gets one of three results:

- **Identical**: configured in every environment, with the same settings.
- **Settings differ**: configured everywhere under the same name, but some
  settings differ. With three or more environments, the ones that match each
  other are grouped as Variant A, B, and so on.
- **Not in every environment**: configured in some environments only.

The page has three tabs:

- **Overview**: share of identical resources, counts for each result, Org
  Groups that differ, and a per-category table.
- **Configuration**: 19 resource categories (Smart Groups, Device
  Profiles, Applications, Compliance Policies, Baselines, Tunnel
  Configurations, Scripts, Sensors, Freestyle Workflows, Drop Ship, Peripherals, Staging,
  Certificate Authorities, Books, VPP Orders, WS1 Content, Windows Patch
  Policies, Phased Deployment Templates, Workspace ONE Assist). Select a resource to
  see its settings side by side, with the differing ones highlighted.
- **Org Groups**: the hierarchies lined up by Org Group name, with presence per
  environment, devices, users and admins, and the resources at each Org Group.

Each tab can show **Differences** or **Everything**, and has a search box.
Every category can be opened, including ones with nothing to compare: the
top of each category shows every environment's status (for example
"Prod: 4 configured · UAT: No permission"), and anything any environment did
collect is listed with its settings.
Environment cards list any category that couldn't be collected, with the
reason.

## How resources are matched and compared

- Resources are matched **by name within a category**. IDs differ between
  tenants, so they can't be used. Duplicate names are numbered (`#2`).
- Settings are compared from the top Org Group's full API records. Where only
  the inventory list exists (names, no settings), a resource is compared by
  name only, and the page says so.
- **Ignore IDs, timestamps and usage counts** (a switch, on by default) leaves
  out fields that always differ between tenants for the same resource: `*Id`,
  `*Uuid`, `version`, owning Org Group fields, created/modified/published
  stamps, and usage counters such as `assignment_count` and device counts. It
  also treats each environment's own API host as equal. App identifiers such
  as `bundle_id` and settings such as `phase_count` are always compared. The
  switch is on every time the page opens.
- **Lists of named entries are compared by name**, not position: a child
  rule, phase or assignment is matched by its name, so a different order in
  another tenant isn't a difference, and a change reads like
  `children[Record Session].permission: 2 → 1`.
- **Smart group references are compared by name.** A field holding smart
  group UUIDs (assignments, exclusions, phase rules) is translated to the
  group names from that environment's own smart groups, so two tenants that
  target groups with the same names match, even though the UUIDs differ. A
  UUID that isn't one of the environment's top Org Group or child Org Group
  smart groups shows as "(unknown smart group)"; a field with no known smart
  group is left out, as before.
- A category that couldn't be collected in an environment is left out for
  that environment, so it is never reported as missing. Its reason is shown
  on that environment's card.

## Different UEM versions

API endpoints vary between UEM versions, so an older environment may not
have an endpoint a newer one does. The tool handles this so a version gap is
never reported as missing configuration:

- Each environment's UEM version (from `GET /api/system/info`) is shown on
  its card, and the Overview notes when the environments' versions differ.
- When an endpoint doesn't exist on an environment's version, that category
  shows **Not on this UEM version** for it and that environment is left out
  of the category's comparison. A 405, or a 404 with an empty or HTML body or
  UEM's "No HTTP resource was found" message, counts as a missing endpoint. A
  404 with a normal UEM error body still means "none configured".
- If only one environment could collect a category, its resources are listed
  under **Only one environment collected** but not compared, and they don't
  count towards the Overview totals.

The missing-endpoint rule is based on how UEM's API answers unknown routes
and hasn't been checked against every UEM version. If a category shows as
"Not on this UEM version" when you know the endpoint exists, collect with
`"verbose": true` and check the response for that call.

## Categories and API coverage

Every endpoint was checked against the UEM API reference (2026-10-20).

| Category | Endpoint | Notes |
|---|---|---|
| Smart Groups, Device Profiles, Applications, Compliance Policies, Scripts, Sensors, Freestyle Workflows, Drop Ship Provisioning, VPP Orders, WS1 Content | As in the WS1 Brownfield Probe | Unchanged. |
| Peripherals | `GET /api/mdm/peripherals/printers/{ogId}` | A 404 means no printers are configured, shown as 0. |
| Books | `GET /api/mam/apps/search?type=Book` | Books are returned by the apps search. The `type=Book` filter value isn't in the reference and is unverified. |
| Device Updates | None | Not collected: not useful for comparing configuration. |
| Staging | `GET /api/mdm/product-components/staging-bundles/search` | Staging bundles. Parameter name tried in both spellings. |
| Baselines | `GET /API/mdm/groups/{orgGroupUuid}/baselines` | Baselines configured at the Org Group. Not in the API reference; the path is confirmed on a live tenant, the response format isn't. A 404 means none configured. (`/api/mdm/baselines/templates` isn't used: it's Omnissa's vendor template catalog, the same on every tenant.) |
| Windows Patch Policies | `POST /API/mdm/targeted-system-updates/search` | Windows (`WIN_RT`) targeted system updates at the Org Group, current versions only, paged 100 at a time. A read-only search. Not in the API reference; the request body is confirmed on a live tenant, the response format isn't. |
| Certificate Authorities | `GET /API/mdm/groups/{orgGroupUuid}/picklists/certificate-authorities` | Replaces Certificates (no endpoint lists certificates). Names only, so CAs are compared by whether they exist, not by settings. CAs UEM generates itself are left out: names that are a 32-character hex string, or start with "Printer and IoT Cert CA". |
| Workspace ONE Assist | `GET /API/system/remote-management/organization-groups/{orgGroupUuid}/configurations?type=DefaultConfigurations&smart_group_uuid=` | The default Assist permission rules, one item per top-level rule (for example Device Remote Control, Tool Management, File Manager, Remote Shell) with its child rules. `permission` values are compared as returned: the API doesn't document what each number means. |
| Phased Deployment Templates | `.../phased-deployments/templates/search` (GET, or POST if GET finds nothing), then `GET /API/mdm/groups/{orgGroupUuid}/phased-deployments/templates/{uuid}` | Each template with its phases (name, type, order, progression, included and excluded smart groups). If a detail call fails, the search entry is compared instead. Templates inherited from a parent Org Group are left out. |
| Tunnel Configurations | `GET /API/mdm/tunnel/configurations?group-uuid={orgGroupUuid}`, then `GET /API/mdm/tunnel/configurations/{uuid}` | Each Tunnel configuration with its full settings. If the detail call fails, its list entry is compared instead. |

The Tunnel, Baselines, Windows Patch Policies and Phased Deployment Template paths aren't in the API
reference; they're confirmed on a live tenant, but their response formats
aren't. A 404 from any of them means none configured. If a category marked
"No API available" is ever needed again, it can be added to `NO_API` in
`lib/report-template.html`; none are listed today.

If Baselines, Books, Staging, Windows Patch Policies, Phased Deployment Templates or Tunnel Configurations come back empty when you know they're
configured, collect with `"verbose": true` under `options` to see each request
and its response code.

## Data handling

- Collection is read-only. Apart from the OAuth token request, every call is
  a GET, except the Windows Patch Policies search, which is a POST that only
  searches (`/API/mdm/targeted-system-updates/search`) and changes nothing.
- Before anything goes into the page, string values under secret-looking field
  names (password, secret, PSK, keys, tokens) and long encoded blobs
  (certificates) become `[REDACTED]`. This always applies.
- By default, email addresses and the runner's OS user name are also redacted.
- Snapshots in `ws1-env-compare-runs/` are **not** redacted: they are the raw
  API responses. The report contains configuration detail too. Share either
  only through approved channels.

## Files

```
ws1-env-compare/
├── Compare-WS1Environments.ps1      # Entry point
├── ws1-compare.config.example.json  # Config template
├── lib/
│   ├── CollectConfig.ps1            # Config-only collection using the probe modules
│   ├── CompareReport.ps1            # Input detection, redaction, packing into the page
│   └── report-template.html         # The page: styles, comparison logic, rendering
├── probe/                           # The probe modules the collector uses (endpoint fixes noted below)
│   ├── OMNISSA_FLINGS_LICENSE.txt
│   └── lib/ Common.ps1, OrgTopology.ps1, ExtractBlueprint.ps1, Eula.ps1
└── samples/sample-report.html       # Example report built from synthetic data
```

The files in `probe/` are copied from blueprint-engine `customer-probe/` at
commit `045ad169` (2026-10-07). `OrgTopology.ps1` and `ExtractBlueprint.ps1`
have since been changed to fix and add the endpoints above, and to tell a
missing endpoint apart from an empty result. Don't copy those two files over
from blueprint-engine until it has the same fixes, or the fixes will be lost. `Common.ps1`, `Eula.ps1` and the license are unchanged and
can be updated by copying.
