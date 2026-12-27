# Caddy viewer source pilot

This candidate stages the canonical Caddy viewer source for the Container Apps Job host. It continues the [Container prototype](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/29) for [host issue #42](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/42) and the [two-host review](https://github.com/nathanmcnulty/azd-reference/issues/129).

The component lock records `maester-caddy-viewer@0.2.2` from [Reference b7c8e44](https://github.com/nathanmcnulty/azd-reference/commit/b7c8e448022b86f6dc85376e4e2b03a57f3dfcb2). The container host shares the Maester 3.0.0 content module and Dockerfile overrides with Azure Automation. Its projection module also requires schema 2.0 manifests and pointers. The policy ledger records the upstream and host hashes for these overrides, and the lock records the host file hashes. Build with `viewer/vendor/Azd.MaesterCaddyViewer` as the Docker context and its `viewer/Dockerfile` as the build file.

Prepare the local Linux x64 image pair from the same locked build context.

```bash
viewer_context=viewer/vendor/Azd.MaesterCaddyViewer
docker build --platform linux/amd64 --file "$viewer_context/viewer/Dockerfile" --target worker \
  --tag maester-viewer-worker:pilot "$viewer_context"
docker build --platform linux/amd64 --file "$viewer_context/viewer/Dockerfile" --target caddy --tag maester-viewer-caddy:pilot "$viewer_context"
```

`infra/viewer-private-stage.bicep` is a separate host stage. It binds the viewer to the existing job's environment and verifies the job's system-assigned identity, subscription tenant, and an existing private, Shared Key-disabled projection target. It composes the canonical viewer and limits the job writer to that projection container. An authorized rollout must capture ownership of the stage's role, app and identity. Verify the separate authentication stage before enabling ingress.

The staged tests compile the host stage and vendored private app and authentication modules. They check that the app has no ingress, that its dedicated identity reads only the projection container, and that the authentication child uses the fixed tenant, client and group before ingress. Run them with PowerShell 7.6 or later, Pester 6.3.0 and `BICEP_CLI_PATH` set to Bicep 0.46.1.

```powershell
Import-Module Pester -RequiredVersion 6.3.0
Invoke-Pester -Path ./viewer/tests -CI
```

## Projection container and private foundation receipt

Run `scripts/Write-MaesterCaddyStageReceipt.ps1 -Phase Initialize` against the exact subscription, tenant, group and storage account. Supply the intended publisher job and principal, environment, verified worker and Caddy digest references and replica count, and pick a new private receipt path. The script verifies the publisher job identity and its one explicit storage setting before opening the receipt, and rechecks them before the Blob request. It performs a create-only Blob request and records HTTP 201 with an ownership marker, or records the existing verified private container as adopted. Supply the returned `DeploymentName` to the reviewed private stage deployment and retain its what-if result. Run `-Phase Record` with the same receipt and target after that deployment succeeds.

The receipt records the exact publisher and reader role IDs, app and identity, and their deployment-operation status after matching the initial parameters and proving the nested deployment was part of the selected parent. If Azure does not confirm creation, the receipt records the resource as unproven. Cleanup requires fresh readback and ownership evidence. Preserve adopted or unproven objects. A partially completed receipt is a reconciliation record, so inspect it and the exact target before retrying.

## Pilot activation

The runner accepts the explicit ACR launcher arguments `acr -EnableCaddyViewerProjection -CaddyViewerTenantId <tenant> -CaddyViewerEnvironment <environment>`. It validates the exact Maester template before authentication, checks both Azure and Graph tenant identity, and publishes only a qualified projection to the fixed `viewer-projection` container. The legacy App Service and mail paths are incompatible with projection. Ordinary ACR and non-ACR invocations keep their existing default command and publication behavior.

The producer and worker both verify the approved Maester 3.0.0 template and content policy. The interactive projection validates the bounded gzip/Base64 result and strips embedded HTML attachments. The projection disables attachment popups, external links and report-to-AI clipboard actions under its strict content policy. The original private report retains the attachments. A 2.x template, result or projection fails verification. The v3 producer and worker require schema 2.0 projection manifests and pointers. Start with an empty projection container or reconcile historical objects through a separately authorized operation before activation. Use a new private foundation receipt and freshly approved image digests for this producer and worker pair.

Before applying the stage or setting the explicit job command, verify the signed immutable worker and Caddy images and their reviewed SBOM and provenance, the exact job and scope, and the approved audience and secret reference. Stage and verify authentication before enabling ingress. A separate owner-reviewed rollout must journal the new role, app and identity for rollback and delete only those owned resources. Follow [native issue #45](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/45) for the access and lifecycle trial.
