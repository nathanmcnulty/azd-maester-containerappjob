# Approved drift input preparation

Maester 3.0.0 approved drift uses native `MT.1060` through a dedicated manual PowerShell invocation. Fresh approval binds the exact bytes of both schema 2.0 manifests and the operator selects the tenant, producer, immutable revision and run explicitly. Ordinary, scheduled and baseline image launches keep drift disabled.

Use PowerShell 7.6+ and import the module from this checkout. The exported
`Initialize-MaesterDriftInput` command requires:

| Argument | Authority and meaning |
| --- | --- |
| `InputRoot` | Existing directory containing only the files below. |
| `StagingParent` | Existing caller-owned normal directory outside InputRoot, protected from untrusted replacement; a fresh private child is allocated. |
| `ExpectedBaselineManifestSha256`, `ExpectedCurrentManifestSha256` | Independent lowercase SHA-256 values from the review record outside the delivered package. |
| `TenantId`, `Environment`, `RunId` | Exact expected target/environment and selected run. GUIDs must be nonzero. |
| `ProducerId`, `ProducerRevision` | Expected export producer label and immutable lowercase Git revision. |
| `MaxAgeMinutes` | Current-input age bound, 1–60 minutes; default 30. At most one minute of future clock skew is tolerated. |
| `Now` | Evaluation clock, default UTC now; injectable for deterministic tests. Production callers must use the trusted host clock. |

The caller must obtain the expected digest and target/producer context from its
trusted orchestration configuration. Computing the expected digest from an
untrusted incoming package does not approve that package. A digest proves bytes,
not who collected them, permission to collect, completeness, provenance or actual
administrator approval. Manifest labels remain producer assertions. The helper
does not authenticate those assertions or acquire a trusted clock.

## Package

All files are UTF-8 JSON without BOM, comments or trailing commas. There are
exactly two manifests and two fixed files per case. Case IDs match
`[a-z][a-z0-9-]{0,31}` and are unique. No directories, scripts, links/reparse
points, extra files or path fields are accepted. Existing ancestor links are
also rejected. JSON property names cannot repeat or collide by case.

```text
baseline-manifest.json
current-manifest.json
case-1.baseline.json
case-1.current.json
```

`baseline-manifest.json` has exactly these fields:

```json
{
  "schemaVersion": "2.0",
  "maesterVersion": "3.0.0",
  "tenantId": "00000000-0000-0000-0000-000000000001",
  "environment": "fixture",
  "host": "containerappjob",
  "revision": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
  "approvalReference": "fixture-only",
  "normalizationRevision": "identity.v1",
  "cases": [{
    "id": "case-1",
    "sha256": "REPLACE_WITH_BASELINE_FILE_SHA256",
    "length": 16,
    "schemaRevision": "fixture.v1",
    "schema": {
      "type": "object",
      "properties": {"enabled": {"type": "boolean"}},
      "required": ["enabled"],
      "additionalProperties": false
    },
    "excludeProperties": []
  }]
}
```

This is a synthetic format illustration, not approval evidence. SHA placeholders
must be replaced with actual lowercase digests before validation.

`current-manifest.json` has exactly `schemaVersion`, `maesterVersion`, `tenantId`, `environment`,
`host`, `runId`, `baselineManifestSha256`, `producerId`, `producerRevision`,
`normalizationRevision`, `capturedAt` and `cases`. Binding values must match the
explicit caller and approved baseline. `capturedAt` is an explicit UTC `Z`
timestamp. All binding headers must be strings and match by ordinal comparison;
JSON booleans, numbers and culture-equivalent text are not accepted. Each case
has exactly `id`, `sha256` and `length`, for the matching
`<id>.current.json`. Baseline and current cases have complete one-to-one parity.
Both file hashes and byte lengths are checked before staging.

The approved baseline digest covers the baseline bytes, schema, normalization
revision, exclusions, immutable source revision and approval reference. Every
input must validate against the approved schema. Root values must be nonempty
objects. This helper validates declared normalization; export producers perform
the actual normalization before creating their JSON.

## Bounds and schemas

Limits are 32 cases, 1 MiB per file including manifests, 16 MiB total including
manifests, and JSON depth 32. Reads use a bounded buffer; verified byte snapshots
are copied, without reopening source data after validation. Changing a source
file later does not change the prepared copy.

Schemas use a closed, reference-free subset: `type`, optional `enum` (1–64
entries), object `properties`/optional `required`/`additionalProperties: false`,
array `items`/`maxItems` (1–256), and string `maxLength` (1–4096). Object schemas
have 1–128 properties. Property/exclusion names are bounded ASCII identifiers
matching `[A-Za-z_][A-Za-z0-9_.-]{0,63}`. Only object, array, string, number,
integer, boolean and null types are accepted. Other keywords, including `$ref`,
patterns and remote schemas, are refused. Upstream comparison still has its
documented limits, including ignoring additional current-only properties;
schema validation does not turn it into a complete bidirectional comparator.

Export producers and approval reviewers must remove secrets, tokens, personal
data and sensitive descriptions before packaging. This is not a general
redactor. The helper emits safe failure codes and no source values, but Maester
comparison reports can include approved input values and differences. Schema
approval must therefore include the privacy of permitted values. Initial suite
qualification uses non-sensitive synthetic data only.

## Owned copies and remaining integration

The returned receipt contains the fresh `StageRoot`, case count/IDs, manifest
digests and run ID. Only `<id>/baseline.json`, `current.json` and generated
`settings.json` are staged. Windows staging disables inherited ACLs and grants
only the current identity full control; Unix uses mode 0700. Source artifacts
and the process drift environment variable are not changed. A failed preparation
cleans only its freshly allocated child. The CLI adapter deletes that exact
receipt-bound directory after invocation and before external publication. Its
outer lifecycle deletes the owned private run root, including JSON, Markdown and
JUnit reports, after success or failure. Input baselines and other runs remain.

The runner requires four native results per approved case. The input-validity checks must pass. The comparison checks may report findings. Missing, extra, duplicate, skipped or error results fail validation. The ordinary built-in assessment still runs. Successful drift runs publish a create-only `maester-approved-drift-<runId>.html.gz` in the existing private archive. The runner refuses configured mail and Web App destinations for this data-bearing mode.

## Offline staging entry point

`scripts/validation/Test-ApprovedDriftStaging.ps1` exercises the maintained
staging helper with synthetic data in an isolated qualification checkout.
Pass an absolute path to the extracted six-file fixture, the expected
target and run fields, and both manifest hashes from a separately reviewed
record. The helper compares the current manifest hash against the same
bytes it parses, before materializing inputs. Each manifest commits to
the files it describes. The command uses the real process clock and the
ordinary 30-minute freshness limit.

```powershell
./scripts/validation/Test-ApprovedDriftStaging.ps1 -EnableApprovedDriftStaging `
  -InputRoot $syntheticInputRoot -ExpectedBaselineManifestSha256 $reviewedBaselineSha256 `
  -ExpectedCurrentManifestSha256 $reviewedCurrentSha256 -TenantId $fixtureTenant `
  -Environment $fixtureEnvironment -RunId $fixtureRunId -ProducerId $producer `
  -ProducerRevision $reviewedProducerCommit
```

The returned receipt records both manifest hashes, the run ID and case
count after the owned stage is removed. It authorizes no dispatch.
Validation uses a fresh private directory. Treat ownership of the input
directory and provenance of the expected digests as caller prerequisites.
This command qualifies staging only. The stock launcher accepts ordinary, runtime validation and approved ACR custom arguments. Use an explicitly managed PowerShell invocation for approved drift.

## Manual CLI opt-in

The runner accepts these explicit arguments in addition to `-EnableApprovedDrift`:

| Runner argument | Input helper argument |
| --- | --- |
| `-DriftInputRoot` | `InputRoot` |
| `-DriftExpectedBaselineManifestSha256` | `ExpectedBaselineManifestSha256` |
| `-DriftExpectedCurrentManifestSha256` | `ExpectedCurrentManifestSha256` |
| `-DriftExpectedTenantId` | `TenantId`; also checked against connected Graph and Az tenant contexts |
| `-DriftEnvironment` | `Environment` |
| `-DriftRunId` | `RunId` |
| `-DriftProducerId` | `ProducerId` |
| `-DriftProducerRevision` | `ProducerRevision` |
| `-DriftMaxAgeMinutes` | `MaxAgeMinutes`, optional, default 30 |

Partial arguments without the switch are refused. Bicep, schedules and environment
variables do not enable this feature. Setup uploads the two helper modules beside
the runner; it does not upload or acquire input packages. Operators must provide
a protected source package and independent approval context, review all permitted
values for privacy, and approve the configured private Blob readers and retention
before any native pilot. The existing archive retention is 365 days. This source integration does not verify live Blob
access or retention. Rolling back means removing the explicit switch and binding
arguments; native rollback still needs qualification.

If partial-stage deletion fails, preparation throws `drift.stagingCleanupFailed`.
The private generated path is retained in `Exception.Data['StageRoot']` for the
trusted caller's recovery; it is not included in the safe error message. Callers
must preserve that recovery context privately and verify cleanup instead of
claiming success. Input errors that occur before allocation never delete a
pre-existing staging-name collision. Trailing directory separators are normalized
before overlap and cleanup checks.
