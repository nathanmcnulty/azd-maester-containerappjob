# Assessment integrity and execution receipts

The ordinary runner verifies structured Maester 3.0.0 evidence before publishing the report to private Blob storage or the optional authenticated Web App.

## Assessment evidence

The runner requires exactly one result from `Invoke-Maester -PassThru`. An emitted PowerShell error stops publication with `assessment.invocationErrors`. The version, catalog and result schema must match the locked runtime. All six outcome counts must reconcile with the test rows and total, and the error count must be zero.

When Pester-format tests run, Pester 6.3.0 writes a separate NUnit3 document. The gate rejects discovery, setup and other engine errors. The XML reader prohibits DTDs and external resolution and bounds the document size. Maester independently generates the JUnit report retained in the execution receipt by digest.

The gate checks native execution diagnostics and every Pester error record. Assertion findings remain valid report results. The report must contain exactly one executed `MT.1068` tenant-creation case and one executed `MT.1069` security-group creation case, plus broader completed coverage. The raw Graph guard validates the Entra recommendation, Defender for Identity health, and Conditional Access discovery inputs. The recommendation and health report rows must cover the instances witnessed in Graph.

The runner requests the fixed `assessment.html` filename inside its owned output
directory and matches it to the result's `OutputFiles.OutputHtmlFile`. It never
selects the newest HTML recursively. The receipt binds that file and JUnit by
SHA-256. Detailed reports/JUnit are not included in the receipt or printed by the
validator; normal report destinations remain unchanged.

## Receipt transport and caller requirements

After the ordinary assessment and publication attempts, the runner uploads a
schema 2 JSON receipt to the existing private Blob container:

`archive/validation-receipts/<CONTAINER_APP_JOB_EXECUTION_NAME>.json`

Azure supplies the execution name. A missing/invalid name fails before identity
connection. The receipt records the execution, UTC start/completion times,
SHA-256 of the runner, evidence module and runtime package lock, actual loaded
module versions, runtime versions, sanitized counters/core outcomes, artifact
hashes, and separate archive/latest/Web App/mail outcomes. It contains no token,
tenant identity, test descriptions, raw errors or report body. Source hashes are
an attestation by the reviewed runner, not a cryptographic defense against a
compromised Blob writer. Native review must still verify the deployed bytes.

`Invoke-JobValidation.ps1` resolves the one storage destination from the selected
job's ARM template. It uses the operator's current, already-authorized Blob data
access. Before starting a job, it performs a bounded List Blobs request with the
receipt prefix and `maxresults=1`. This verifies that data-read route, not the
future receipt GET itself. After Azure reports `Succeeded`, the helper must GET
the exact execution receipt and validate it against this checkout's expected
source/lock, modules, time window and configured publication destinations. It
never falls back to an earlier receipt, a global latest JSON, HTML, or Azure
status. Blob requests use a validated account name, fixed HTTPS Azure hostname,
and disabled redirects. No role or permission is granted by the helper.

An operator without the existing data access receives a pre-start failure. A
receipt GET denied after preflight, a missing, stale, malformed, duplicate-key,
wrong-execution/source/runtime receipt, or failed required publication remains a
validation failure. `-PassThru` returns `ValidationPassed = true` only with valid
assessment and publication evidence. It also returns their sanitized summaries
and source hashes so policy findings are not confused with infrastructure health.
The archive upload remains best effort for ordinary production execution, but a
failed archive outcome cannot pass the qualification helper. Receipt upload
failure terminates the runner.

## Mail and optional scopes

The ordinary runner dispatches optional mail through Maester after it verifies
the structured assessment, engine output and report. Before sending, it conditionally
creates an execution-specific marker in the configured private latest-report container using the
job's existing Blob identity. Unauthorized, uncertain or already claimed requests
fail the run before mail. A send error fails the run with an unverified outcome.
A new replica of the same execution cannot send again while the claim exists.
Another scheduled execution gets its own claim.

A process that stops between claiming and dispatch may lose the notification.
The claim prefix is outside the archive lifecycle and separate from the exact
`latest.html` object used for report readback. The dedicated job process
disables the Graph SDK retry handler for the sender call and restores the
prior request setting afterward. Neither claim creation nor sender completion
verifies delivery.

Native qualification must call `Invoke-JobValidation.ps1 -RequireNoMail`, which
refuses a nonempty `MAIL_RECIPIENT` before starting a job.

Normal postprovision calls the helper without that switch and supports
`MAIL_RECIPIENT`. The helper validates assessment integrity and Blob/Web App
publication and expects `UpstreamUnverified` for configured mail. Its
`ValidationScope` is `AssessmentAndBlobWebAppPublication`, and
`MailDeliveryVerified` is always false.

The [approved drift mode](drift-input-contract.md) uses separate input and result evidence and publishes a create-only archive. It has no default assessment receipt. Native qualification still covers provider entitlement, scheduling, enabled connectors, private report access, retention and owned cleanup.

## Sources

- [Maester invocation](https://maester.dev/docs/configuration/invoke-maester)
- [Azure built-in execution environment variables](https://learn.microsoft.com/azure/container-apps/environment-variables#built-in-environment-variables)
- [Blob List operation](https://learn.microsoft.com/rest/api/storageservices/list-blobs)
