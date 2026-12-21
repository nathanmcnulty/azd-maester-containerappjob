# Caddy viewer source pilot

This candidate stages the canonical Caddy viewer source for the Container Apps Job host. It continues the [Container prototype](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/29) for [host issue #42](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/42) and the [two-host review](https://github.com/nathanmcnulty/azd-reference/issues/129).

The component lock records `maester-caddy-viewer@0.1.0` from [Reference commit 9f9f883](https://github.com/nathanmcnulty/azd-reference/commit/9f9f883ff413b1450e9ef1f18a128f0ff9f983a9). All 13 managed files, including the prototype source ledger, came from the Reference synchronizer. Build with `viewer/vendor/Azd.MaesterCaddyViewer` as the Docker context and its `viewer/Dockerfile` as the build file.

The staged tests compile the vendored private app and authentication modules. They check that the app has no ingress, that its dedicated identity reads only the projection container, and that the authentication child uses the fixed tenant, client and group before ingress. Run them with PowerShell 7.6 or later, Pester 6.2.0 and `BICEP_CLI_PATH` set to Bicep 0.46.1.

```powershell
Import-Module Pester -RequiredVersion 6.2.0
Invoke-Pester -Path ./viewer/tests -CI
```

## Input required for runner and deployment wiring

The canonical converter accepts the Maester 2.2.0 report template with SHA-256 `a7b8dae3d5932c3096fa98709aaab9e9c1ebbfb83b5519e524b734ec751e3416`. The maintained Maester 2.3.0 package provides template `274843aa18e7e3a0637622820eb6c1109b7fa4ad89919abe76816325065eaf4f`. Calling the vendored converter with the 2.3.0 template returns `Viewer template is not the approved Maester template.` Updating the producer contract requires a reviewed converter and worker image for the same template, including the report-content and browser checks.

Activation requires signed immutable worker and Caddy image digests and their reviewed SBOM and provenance, an approved audience and secret reference, and the host-owned publication and cleanup integration. The job publisher needs write access scoped to the private projection container. The viewer uses the separate reader identity. Keep the optional viewer selections mutually exclusive and default off. The ordinary App Service path continues to use `IncludeWebApp`. Follow [native issue #45](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/45) for the access and lifecycle trial after integration.
