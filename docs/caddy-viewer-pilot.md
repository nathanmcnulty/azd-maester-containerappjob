# Caddy viewer source pilot

This candidate stages the canonical Caddy viewer source for the Container Apps Job host. It continues the [Container prototype](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/29) for [host issue #42](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/42) and the [two-host review](https://github.com/nathanmcnulty/azd-reference/issues/129).

The component lock records `maester-caddy-viewer@0.2.0` from [Reference main 3218802](https://github.com/nathanmcnulty/azd-reference/commit/32188027b6510f3dc36d8cb630583234cf0e4ea5). All 14 managed files, including the prototype source ledger, came from the Reference synchronizer. Build with `viewer/vendor/Azd.MaesterCaddyViewer` as the Docker context and its `viewer/Dockerfile` as the build file.

Prepare the local Linux x64 image pair from the same locked build context.

```bash
viewer_context=viewer/vendor/Azd.MaesterCaddyViewer
docker build --platform linux/amd64 --file "$viewer_context/viewer/Dockerfile" --target worker \
  --build-arg MAESTER_VERSION=2.3.0 \
  --build-arg MAESTER_SHA256=95f720822d04271f5e15f4665bc017111dc72e17b97e5d0525cb4ec2ff5bd0b0 \
  --build-arg MAESTER_TEMPLATE_SHA256=274843aa18e7e3a0637622820eb6c1109b7fa4ad89919abe76816325065eaf4f \
  --tag maester-viewer-worker:pilot "$viewer_context"
docker build --platform linux/amd64 --file "$viewer_context/viewer/Dockerfile" --target caddy --tag maester-viewer-caddy:pilot "$viewer_context"
```

`infra/viewer-private-stage.bicep` is a separate host stage. It binds the viewer to the existing job's environment and verifies the job's system-assigned identity, subscription tenant, and an existing private, Shared Key-disabled projection target. It composes the canonical viewer and limits the job writer to that projection container. An authorized rollout must capture ownership of the stage's role, app and identity. Verify the separate authentication stage before enabling ingress.

The staged tests compile the host stage and vendored private app and authentication modules. They check that the app has no ingress, that its dedicated identity reads only the projection container, and that the authentication child uses the fixed tenant, client and group before ingress. Run them with PowerShell 7.6 or later, Pester 6.2.0 and `BICEP_CLI_PATH` set to Bicep 0.46.1.

```powershell
Import-Module Pester -RequiredVersion 6.2.0
Invoke-Pester -Path ./viewer/tests -CI
```

## Pilot activation

The runner accepts the explicit ACR launcher arguments `acr -EnableCaddyViewerProjection -CaddyViewerTenantId <tenant> -CaddyViewerEnvironment <environment>`. It validates the exact Maester template before authentication, checks both Azure and Graph tenant identity, and publishes only a qualified projection to the fixed `viewer-projection` container. The legacy App Service and mail paths are incompatible with projection. Ordinary ACR and non-ACR invocations keep their existing default command and publication behavior.

The converter at 0.2.0 supports the exact Maester 2.3.0 template with SHA-256 `274843aa18e7e3a0637622820eb6c1109b7fa4ad89919abe76816325065eaf4f`. The worker must use the same template. The explicit build arguments above select it because this Reference revision's Dockerfile defaults to 2.2.0.

Before applying the stage or setting the explicit job command, verify the signed immutable worker and Caddy images and their reviewed SBOM and provenance, the exact job and scope, and the approved audience and secret reference. Stage and verify authentication before enabling ingress. A separate owner-reviewed rollout must journal the new role, app and identity for rollback and delete only those owned resources. Follow [native issue #45](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/45) for the access and lifecycle trial.
