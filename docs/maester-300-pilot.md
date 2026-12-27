# Maester 3.0.0 runtime and approvals

The normal runtime lock selects Maester 3.0.0, Pester 6.3.0 and Microsoft.Graph.Authentication 2.42.0 for broad built-in assessments. It respects the configured Azure, Exchange and Teams connectors. The default uses the existing grants.

The default excludes two families that require new application roles.
`CIS.M365.5.3.2` and `CIS.M365.5.3.3` use `AccessReview.Read.All`.
`MT.1238` through `MT.1251` use `DeviceManagementApps.Read.All`.
Set `MAESTER_ENABLE_ADDITIONAL_GRAPH_CHECKS=true` on the job to select these
checks. An administrator can grant those roles separately to the runtime
identity after review. Enabling the checks grants no permissions.

The runner validates raw Graph discovery for Entra recommendations, Defender for Identity health issues and the Conditional Access What If inputs. The report must account for the recommendation and health issue instances returned by Graph. The evidence gate checks independent raw NUnit3 output when the Pester engine runs and requires completed core checks. Policy findings are recorded in successful assessments. Discovery errors and unverified report bytes block publication.

Obtain fresh approvals for [custom packages](custom-test-packages.md) and [drift](drift-isolation.md). Roll back only to a verified 3.0.0 artifact and select an approved 3.0.0 mode. Earlier package, drift and deployment evidence remains historical.

```powershell
./tests/Invoke-Maester300ApprovedPaths.ps1 -ModulePackageDirectory $lockedModuleCache
```

The offline exercise verifies an approved Pester package and the native drift engine with inert data. Live provider entitlement and private report access are subject to separate native validation.

The [paired Caddy projection](caddy-viewer-pilot.md) uses the Maester 3.0.0 content policy.
