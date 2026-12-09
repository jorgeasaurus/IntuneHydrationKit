# Smoke test contract

The weekly smoke test runs the module and the web app (`jorgeasaurus/IntuneHydrationKit-WebApp`) against a dev tenant and compares what each tool did. This folder holds the data both runs share. The module build does not ship it.

| File | Content |
|---|---|
| `smoke-results.schema.json` | JSON Schema of `smoke-results.v1`, the results file both tools write |
| `expected-outcomes.json` | Outcomes on the dev tenant that are known and are not a success, and differences between the tools that are known |
| `expected-outcomes.schema.json` | JSON Schema of `expected-outcomes.json` |
| `settings.core.template.json`, `settings.apps.template.json`, `settings.cis.template.json` | The module settings of each slice. `New-SmokeSettings.ps1` fills in the tenant, the phase and the report folder |

The scripts that write and read these files are in `scripts/smoke/`. These four call no Graph:

| Script | What it does |
|---|---|
| `SmokeCommon.psm1` | Naming rule, join key, sub code parser, JSON read and write |
| `ConvertTo-SmokeResult.ps1` | Turns the module's `Hydration-Summary.json` into a `smoke-results.v1` file, or an aborted one when the report is missing or the run threw. Its help lists how each `Action` and `Skipped` status becomes an outcome |
| `Get-SmokeClassification.ps1` | Gives every result item a verdict and writes `classification.json` |
| `Compare-SmokeResult.ps1` | Compares the module and web app results of one slice and phase and writes `parity.json` |

They throw when an input cannot be read. Findings never make the classifier or the compare fail. The caller reads `findings` from the output. The scripts of the workflow are in [The tenant-smoke workflow](#the-tenant-smoke-workflow).

## Naming rule

A run has one prefix, for example `[smokeps] `. Its tag is the prefix trimmed, `[smokeps]`. A name is smoke-named when it starts with `<tag> ` or ends with ` - <tag>`, ignoring case. The suffix form exists because the module names mobile apps `X - [IHD]`.

| Tool | Prefix | Tag |
|---|---|---|
| Module | `[smokeps] ` | `[smokeps]` |
| Web app | `[smokeweb] ` | `[smokeweb]` |

The tags have no hyphen because Graph answers 400 to an Autopilot deployment profile whose name or description has one.

The sweeper, the inventory compare and the delete plan check compare the tag with its case (`Test-SmokeName -CaseSensitive`), so `[SMOKEPS] X` is never treated as the run's own object.

`Get-SmokeTag`, `Test-SmokeName` and `Remove-SmokeTag` implement the rule. They throw for any tag that is not `[smoke<name>]` (the older `[smoke-<name>]` is still accepted for sweeping leftovers), so a smoke script cannot match `[IHD]` objects.

## Results format

Each tool writes one `smoke-results.v1` file per slice (`core`, `apps`, `cis`) and phase (`create`, `delete-plan`, `delete`). `smoke-results.schema.json` defines every field.

```json
{
  "schema": "smoke-results.v1",
  "tool": "module",
  "toolVersion": "1.4.3",
  "toolSha": "<commit or null>",
  "catalogSha": "<module commit the templates come from, or null>",
  "slice": "core",
  "phase": "create",
  "mode": "live",
  "prefix": "[smokeps] ",
  "aborted": false,
  "abortMessage": null,
  "items": [
    {
      "category": "conditionalAccess",
      "templatePath": "ConditionalAccess/Block legacy authentication.json",
      "name": "Block legacy authentication",
      "rawName": "[smokeps] Block legacy authentication",
      "objectType": "ConditionalAccessPolicy",
      "outcome": "created",
      "graphStatus": null,
      "graphCode": null,
      "subCode": null,
      "message": null,
      "id": "<object id or null>"
    }
  ]
}
```

- `category` is the module import key, for example `conditionalAccess` or `mobileApps`.
- `templatePath` is relative to `Templates/`, with `/` separators. It is `null` when the tool does not know it.
- `name` is the object name without the smoke tag. `rawName` is the name the tool reported.
- `outcome` is `created`, `updated`, `skipped-exists`, `skipped-gated`, `skipped-inuse`, `skipped-other`, `failed`, `deleted`, `would-create` or `would-delete`. A success is `created`, `updated`, `deleted`, `would-create` or `would-delete`.
- `subCode` is the leading number of a Graph message, for example `1267` in `1267: Cannot create...`. `Get-SmokeSubCode` parses it. A single-request failure starts with `HTTP <status> - ` and a label (`Invalid request - `, `<errorCode> - ` or ` - `), and the code after them counts as leading: `HTTP 400 - Invalid request - 1267: Cannot create...` gives `1267`. The code is read for any status. `graphStatus` holds the status. A skip reason that replaces the Graph message keeps the Graph code, as in the web app: `Requires a Microsoft Agent 365 or Microsoft 365 E7 license` gives `1267`, `Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, ...` gives `1342`, and a reason that starts with `Requires tenant authorization for Microsoft Graph private preview feature: ` gives `1101`. The module's pre-flight skip `Requires private preview: <feature>` has no Graph code, so its `subCode` is `null`.
- `attempts` is optional: a Win32 app create that recorded its app attempts has it (the apps that the create made, the published one included), and every other item leaves it out. It is not a required field of `smoke-results.v1`, so the schema version does not change. The module converter writes it from `Attempts` in `Hydration-Summary.json`. `Compare-SmokeResult.ps1` compares outcomes and ignores it.

The join key is `category` + `templatePath` + `name`, ignoring case, with runs of whitespace collapsed. When an item has no `templatePath`, the key is `category` + `name`. `Get-SmokeJoinKey` returns `category|templatePath|name`, or `category||name` without a path.

## Classification

`Get-SmokeClassification.ps1 -ResultsPath <files> -ExpectedOutcomesPath <file> -OutFile <file>` gives each item the first verdict that applies. "The entry" is the entry in `expected-outcomes.json` for the item, the phase and the tool. An entry that names only the other tool does not count.

| Observed | The entry | Verdict | Finding |
|---|---|---|---|
| `skipped-exists` in a `create` phase | any | `collision` | yes |
| `skipped-inuse` in a `delete` phase | any | `regression` | yes |
| `failed` with `graphStatus` 429 or a throttling message | any | `throttled` | yes |
| A success | none, or it expects a success | `ok` | no |
| `would-create` or `would-delete` | expects a non-success | `ok`, because a dry run cannot see the gate | no |
| `created`, `updated` or `deleted` | expects a non-success | `fixed`. Remove or change the entry. | no |
| `skipped-other` with the message `Not found in tenant` or `Already deleted` in a `delete-plan` or `delete` phase | none | `ok`: nothing to delete, for example a template the create could not make. A delete that misses an object leaves it to the sweeper, whose report makes that a finding | no |
| A non-success | none | `regression` | yes |
| A non-success that matches the entry | present | `expected` | no |
| A non-success that does not match the entry | present | `regression-changed` | yes |

A results file with `aborted: true` adds one record with the verdict `aborted`, which is a finding.

`classification.json` has `findings` (the total), `summary` (one row per results file with counts per verdict), `items` and `missingExpected`. Each record in `items` has `tool`, `slice`, `phase`, the item's `category`, `templatePath`, `name`, `outcome`, `graphStatus`, `graphCode`, `subCode` and `message`, and then `verdict`, `finding`, `reason` and `entryIssue`. `missingExpected` lists each entry for the tool and phase that no item matched in a file where the entry's category ran. Such an entry usually names a template that was renamed or removed.

## Parity

`Compare-SmokeResult.ps1 -ModuleResultsPath <file> -WebAppResultsPath <file> -ExpectedOutcomesPath <file> [-ModuleCatalogManifestPath <file> -WebAppCatalogManifestPath <file>] -OutFile <file>` compares one slice and phase.

If a results file is missing or its run aborted, `parity.json` has `evaluated: false` and a `reason`. Parity that was not evaluated is never a pass.

A category in `notComparable` is never joined. Today that is `mobileApps`. The output lists its `reason` and the outcome counts per tool, and its items never count as a match or a finding.

Every other item is joined on the join key. When any item of a `category` + `name` has no `templatePath`, both tools' items of that `category` + `name` are joined on `category` + `name`. Each key becomes one record in `items`:

| Case | When | Finding |
|---|---|---|
| `match` | Both tools succeeded. | no |
| `known-difference` | An entry names both tools and matches both items. | no |
| `same-failure` | Neither tool succeeded, with the same `subCode`, else the same `graphCode`, else the same `outcome`. | no |
| `different-failure` | Neither tool succeeded, and the failures differ. The classification reports each side. | no |
| `catalog-differs` | One tool succeeded, or one tool has the item, and the template's hash differs between the two catalog manifests. | no |
| `parity-regression` | One tool succeeded and the other did not. | yes |
| `only-in-module`, `only-in-webapp` | Only one tool has the item. | yes, unless `onlyIn` names it |
| `ambiguous` | The key is not unique within one tool, so the items were not compared. | no |

Each record has `case`, `finding`, `category`, `templatePath`, `name`, `reason` and `entryIssue` from the entry that explains it, and the `module` and `webapp` items under that key as arrays.

`parity.json` also has `findings`, `summary` (counts per case), `notComparable`, both `catalogSha` values and `pinDrift`. `pinDrift` is true when the web app's templates come from another module commit, and `null` when either SHA is unknown. Pass both catalog manifests, `Templates/catalog.manifest.json` at each commit, to turn a template that changed between the commits into `catalog-differs`.

## Add an expected outcome

Add an entry only for an outcome you understand, such as a licence gate, a preview feature or a tracked bug.

1. Copy the item's `category`, `name` and `templatePath` from `classification.json`. A Conditional Access policy's name is its template file name without `.json`.
2. Add an object to `entries` in `expected-outcomes.json`:

   ```json
   {
     "category": "conditionalAccess",
     "name": "Block all agent users from accessing resources",
     "templatePath": "ConditionalAccess/Block all agent users from accessing resources.json",
     "phase": "create",
     "expect": {
       "module": { "outcome": "skipped-gated", "subCode": "1267" },
       "webapp": { "outcome": "skipped-gated", "subCode": "1267" }
     },
     "reason": "Needs a Microsoft Agent 365 or Microsoft 365 E7 licence",
     "issue": "jorgeasaurus/IntuneHydrationKit#48",
     "added": "2026-12-07"
   }
   ```

   - `expect` names one tool or both. Name both tools to make a difference between them a `known-difference` in parity.
   - `outcome` is required. `subCode`, `graphCode` and `messagePattern` are optional, and every one you give must match. `messagePattern` is a regular expression that ignores case. When the item has no `subCode`, the classifier looks for `<subCode>` as a whole word in the message.
   - `templatePath` and `issue` are optional. Two entries for the same `category`, `name` and `phase` need different template paths.
3. For a template that only one tool ships by design, add an object to `onlyIn` instead. For a category with no shared catalog, add it to `notComparable`.
4. Run `Invoke-Pester -Path ./Tests/Smoke`. The tests check the keys, the outcome names, that each `templatePath` exists in `Templates/catalog.manifest.json`, that each `messagePattern` compiles and that no two entries name the same object.

When `fixed` appears, the gate is gone or the bug is fixed. Remove the entry or change its `outcome`.

## The tenant-smoke workflow

`.github/workflows/tenant-smoke.yml` runs both tools against the dev tenant, one after the other. It has only a manual trigger for now. Its steps are thin: each calls a script in `scripts/smoke/`, and `Tests/Smoke/` covers each script with a mocked Graph.

### Modes and inputs

| Input | Values |
|---|---|
| `mode` | `offline`: both tools against an in-process fake Graph, no credential and no environment. `inventory`: guard, inventory and a sweep preview, GET requests only. `dry-run`: both tools in preview, GET requests only. `live`: create, delete-plan check, delete. |
| `tools` | `both`, `module`, `webapp` |
| `slices` | Comma list of `core`, `apps`, `cis` |
| `categories` | Optional module import keys for a small run. Needs `tools: module`: the web app runner has no category filter. |
| `webapp_ref` | `dev` or `main` |
| `keep_objects` | `live` only. Skips the tool delete and the sweeps of the tool jobs and the final sweep, and lists the objects in the issue `Smoke objects left in the dev tenant`. The next live run's preflight sweep removes them. |

`Resolve-SmokeConfig.ps1` checks the inputs. A scheduled run (added later) maps to `live`, `both`, all slices, `webapp_ref` `dev`.

### Jobs

```
config -> offline                                   (mode offline: no environment, no id-token)
config -> preflight -> module-core -> webapp-core -> module-apps -> webapp-apps -> module-cis -> webapp-cis
       -> final-sweep (always, live) -> compare (no environment) -> report (issues: write, no environment)
```

Every tenant job has the static environment `dev-tenant-smoke` and `id-token: write`. A tool job runs only when `preflight` succeeded. Each tenant job takes an inventory first and compares it with one taken at its end, so no inventory leaves the job. The workflow sets `SMOKE_GRAPH_READ_ONLY` in every mode but `live`, and the harness then refuses any request other than GET.

A tool job: inventory, create, delete plan, delete (live), sweep of its own tag (always), inventory and verify (always), secret scan, upload. Each step mints its own token with `Get-SmokeGuardedToken.ps1`, which runs the tenant guard before the token is used.

The `preflight` and `final-sweep` jobs sweep and compare both `[smokeps]` and `[smokeweb]`.

### Scripts

| Script | What it does |
|---|---|
| `SmokeTenant.psm1` | The collections both tools write to, in sweep order; Graph requests with retry, paging on the same host and the read-only switch; the case-exact smoke-name test |
| `Get-SmokeGraphToken.ps1` | GitHub OIDC token to app-only Graph token. Masks both, prints `expires_in` only |
| `Assert-SmokeTenant.ps1` | Tenant guard: the variable, the token's `tid`, `appid`/`azp` and `roles`, and `GET /organization`. Exit 1 on any miss |
| `Get-SmokeGuardedToken.ps1` | Mints the step's token and runs the guard on it; throws when the guard fails |
| `New-SmokeSettings.ps1` | The module settings file of one slice and phase |
| `Invoke-SmokeModulePhase.ps1` | One module phase, its results, log copy and created ids. A pre-flight abort runs once more after 60 s |
| `Invoke-SmokeWebAppPhase.ps1` | One web app phase through `npm run smoke`, its results and created ids |
| `Assert-SmokeDeletePlan.ps1` | Exit 1 unless every `would-delete` name is smoke-named, case included, and no target existed before the run under another name |
| `Get-SmokeInventory.ps1` | Inventory of every collection: id, name, change time, Conditional Access state, app content version and size. Only a collection that needs a licence (remediations, driver updates) may answer 400, 403 or 404 and be recorded as not readable; any other read failure throws and writes no inventory |
| `Remove-SmokeObject.ps1` | The sweeper: smoke-named objects and recorded ids, dependents first, each read again before its delete; refuses a Conditional Access policy that is not disabled. A collection it cannot list, other than a licence gate, is a failure; it still sweeps the others |
| `Compare-SmokeInventory.ps1` | Exit 1 when a pre-existing object is missing, added or changed (renamed to a smoke name included), or a smoke object is left. Writes only the diff and the smoke objects |
| `Invoke-SmokeOffline.ps1` | The module's offline run under Pester (`SmokeOffline.Pester.ps1`) against the fake tenant of `SmokeFakeTenant.ps1` |
| `Invoke-SmokeCompare.ps1` | Classification of every results file and parity per slice and phase |
| `Write-SmokeSummary.ps1` | The step summary, `verdict.json` and the leftover list. The end state comes only from the inventory of the last tenant job that ran; without it the run is red and the leftover issue is left alone |
| `Update-SmokeIssue.ps1` | Opens, comments on or closes a tracking issue (label `smoke-test`, exact title) |
| `Test-SmokeArtifactSecret.ps1` | Exit 1 when a file to upload holds a JWT or a `Bearer` token |

The report job fails the run when there is a finding (classification, parity, sweep, inventory) or a job failed. In `live` runs it opens or closes `Smoke objects left in the dev tenant`; the full configuration (both tools, all slices, no categories) also updates `Weekly tenant smoke test failing`.

Run the module's offline mode locally with `./scripts/smoke/Invoke-SmokeOffline.ps1 -OutDir ./smoke-out`.
