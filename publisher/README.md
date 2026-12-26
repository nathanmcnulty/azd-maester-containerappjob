# Offline Static Web Apps publisher contract

This directory is the Container Apps Job source integration for [host #43](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/43). A trusted publisher can prepare a synthetic report bundle and evaluate lifecycle evidence offline. The assessment job, azd hooks, Bicep and container image do not load this directory. There is no production publisher, Azure transport, IaC deployment, or credential accessor.

The six executable source files under `vendor/` are byte-identical to the [reviewed Reference prototype](https://github.com/nathanmcnulty/azd-reference/tree/d64d4d66143e1b71866fd312bdd916f6786e4958/examples/swa-report-viewer), Git tree `df21aa38021a9681726c1e16ac7662a9eb402dfb`. The local lock pins that source and its file digests. Use a trusted immutable checkout. An artifact hash is an integrity binding to trusted metadata.

## Publisher entry point

`prepareReportViewer({ selection, host, approval, projectionBytes })` takes the reference preparation approval, the existing host's tenant/subscription/environment values, and one bounded projection from the approved report source. The trusted caller supplies these separately from the report bytes. Selection accepts the azd string values for `INCLUDE_WEB_APP`, `INCLUDE_CONTAINER_WEB_APP` and `INCLUDE_STATIC_WEB_APP`. Only one may be true and an omitted selection is off. `INCLUDE_STATIC_WEB_APP` selects this offline publisher path only. Existing `INCLUDE_WEB_APP` continues through its original App Service path. No new environment switch is consumed by the assessment job.

The bundle contains fixed sanitized HTML, configuration, and a fixed callback mapping the exact tenant's `Report.Reader` claim to `report_reader`. It denies missing, invalid, duplicate, cross-tenant and overage claims without calling Graph. The managed SWA platform must isolate the callback. Before any live adoption, approve a publisher identity/access model that can read only the intended projection input. Keep the deployment credential in the separate trusted publisher. [SWA custom authentication](https://learn.microsoft.com/en-us/azure/static-web-apps/authentication-custom)

Use the local host entry point with an explicitly selected azd environment, tenant, subscription and resource group. The environment must store `INCLUDE_STATIC_WEB_APP=true`. An existing `WEB_APP_ENABLED=true` blocks SWA selection even when a proposed flag says otherwise. The entry point passes only the viewer flags and host binding to the local publisher and checks the approval file's separately supplied SHA-256 before writing. Supply a fresh output directory and run with PowerShell 7.6+ and Node.js 26 LTS.

```powershell
./publisher/Prepare-MaesterSwaArtifact.ps1 -EnvironmentName $environment -TenantId $tenantId `
    -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroup `
    -ApprovalPath $approvalPath -ApprovalSha256 $approvedDigest `
    -ProjectionPath $projectionPath -OutputDirectory $newOutputDirectory
```

The returned manifest digest identifies a staged local artifact. Review and authorize any provider deployment separately.

## Offline lifecycle evidence

| Contract | Evidence required |
| --- | --- |
| Role revocation | Exact site, artifact, and approved test subject. Establish access before removal, then observe denial for both the existing session and a fresh session within the approved time window. Callback fixtures establish only claim mapping. |
| Credential reset | Match the fresh owned-site state to the approved state. Reconcile the same operation with the credential epoch advanced, the old credential denied, the replacement accepted, and deployment, artifact and authorization state preserved. The contract handles credential outcomes only. [Deployment token documentation](https://learn.microsoft.com/en-us/azure/static-web-apps/deployment-token-management) |
| Owned rollback | Verify the exact older artifact and trusted ownership receipt for this site. Require the original authorization fingerprint and keep the current credential epoch. Verify the new provider deployment identity, the restored artifact and route policy. The publisher generation advances even when it serves an older artifact. |
| Owned cleanup | Bind one created site and the approved preserved inventory digest. Confirm exact site absence and unchanged adopted and shared inventory. |

`planChange` and `reconcileChange` are pure approval and readback checks. The offline host in `offline-lifecycle.cjs` exercises them through an injected filesystem fixture. Use one caller-owned journal root for the selected qualification. The host reserves one journal per physical ARM site and flushes the intent before dispatch. An existing journal rejects every new start for that site, including a different operation ID. `reopenOfflineChange` only reconciles that intent or reads its recorded resolution. It neither dispatches nor removes the journal. An unchanged state alone does not establish nonexecution.

The cleanup regression terminates the publisher process after the fake provider changes site state but before acknowledgement. A new process must verify the same operation, read exact site absence, and recompute the preserved inventory digest from separate adopted/shared inventory readback. The rollback regression prepares the bundle through the maintained PowerShell command with a fixture `azd`. Credential outcomes and deployment identities in these regressions come from the filesystem fixture. The host supplies no Azure transport or deployer activation.

[Reference #128](https://github.com/nathanmcnulty/azd-reference/issues/128) completed the prototype source review. The [native acceptance checklist](https://github.com/nathanmcnulty/azd-reference/blob/d64d4d66143e1b71866fd312bdd916f6786e4958/docs/swa-viewer-native-acceptance.md) still requires preview-role-source acceptance, real audience and route proof, exact Standard/Node/FIC readback, publisher admission, live token rotation and recovery, and approved cleanup. The real Maester report adapter and actual HTML compatibility are separate. This source integration leaves those gates pending.

## Local validation

Use the latest Node.js 26 LTS patch (`26.x`) for the local publisher and CI.
The fixtures use Node built-ins and PowerShell 7.6+ with a synthetic `azd`.
Run both suites from the repository root without installing npm packages.

```sh
node --test tests/SwaPublisher.test.cjs tests/SwaPublisherLifecycle.test.cjs
```

The assessment container continues to run PowerShell. The publisher's Node
version does not select the runtime of the packaged callback. The
[managed Static Web Apps API runtime list](https://learn.microsoft.com/en-us/azure/static-web-apps/languages-runtimes#api)
does not currently include Node.js 26. The vendored callback and the separate
App Service report viewer retain their pinned runtimes. Changing those pins
requires separate component review and native validation.
