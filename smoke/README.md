# Smoke test contract

The weekly smoke test runs the module and the web app (`jorgeasaurus/IntuneHydrationKit-WebApp`) against a dev tenant and compares what each tool did. This folder holds the data both runs share. Nothing in it calls Graph, and the module build does not ship it.

| File | Content |
|---|---|
| `smoke-results.schema.json` | JSON Schema of `smoke-results.v1`, the results file both tools write |
| `expected-outcomes.json` | Outcomes on the dev tenant that are known and are not a success, and differences between the tools that are known |
| `expected-outcomes.schema.json` | JSON Schema of `expected-outcomes.json` |

The scripts that write and read these files are in `scripts/smoke/`. None of them calls Graph.

| Script | What it does |
|---|---|
| `SmokeCommon.psm1` | Naming rule, join key, sub code parser, JSON read and write |
| `ConvertTo-SmokeResult.ps1` | Turns the module's `Hydration-Summary.json` into a `smoke-results.v1` file, or an aborted one when the report is missing. Its help lists how each `Action` and `Skipped` status becomes an outcome |
| `Get-SmokeClassification.ps1` | Gives every result item a verdict and writes `classification.json` |
| `Compare-SmokeResult.ps1` | Compares the module and web app results of one slice and phase and writes `parity.json` |

The scripts throw when an input cannot be read. Findings never make the classifier or the compare fail. The caller reads `findings` from the output.

## Naming rule

A run has one prefix, for example `[smoke-ps] `. Its tag is the prefix trimmed, `[smoke-ps]`. A name is smoke-named when it starts with `<tag> ` or ends with ` - <tag>`, ignoring case. The suffix form exists because the module names mobile apps `X - [IHD]`.

| Tool | Prefix | Tag |
|---|---|---|
| Module | `[smoke-ps] ` | `[smoke-ps]` |
| Web app | `[smoke-web] ` | `[smoke-web]` |

`Get-SmokeTag`, `Test-SmokeName` and `Remove-SmokeTag` implement the rule. They throw for any tag that is not `[smoke-<name>]`, so a smoke script cannot match `[IHD]` objects.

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
  "prefix": "[smoke-ps] ",
  "aborted": false,
  "abortMessage": null,
  "items": [
    {
      "category": "conditionalAccess",
      "templatePath": "ConditionalAccess/Block legacy authentication.json",
      "name": "Block legacy authentication",
      "rawName": "[smoke-ps] Block legacy authentication",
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
- `subCode` is the leading number of a Graph message, for example `1267` in `1267: Cannot create...`. `Get-SmokeSubCode` parses it.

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
       "module": { "outcome": "failed", "subCode": "1267" },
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
