# Setup identity and reviewed consent migration

This deployment uses Maester 3.0.0 with the existing reviewed permission baseline. See the [runtime, coverage and approval contract](maester-300-pilot.md).

This host uses Maester hooks 3.2.0 and Graph coordinator 1.3.0.
See [the component lockfile](../azd-components.lock.json) for exact pins.
The coordinator source revision is `40013324a7025303a1520da5bef07761f4329caf`.

## Sign in as the setup operator

Use [administrator sign-in](operator-authentication.md) with the selected Azure
CLI tenant and the standard Graph PowerShell SDK session. The setup plan
continues to bind the verified account, runtime target, and scope union.
Generate a fresh plan when changing the operator session.


## Interactive teardown

Run `azd down` in an interactive terminal and omit `--no-prompt`. When external cleanup records remain, the managed PreDown hook refuses the interactive path in CI, with `AZD_NON_INTERACTIVE=true`, or when stdin is redirected, before removing owned locks or Azure resources. The guard checks actual prompt availability; it does not promise that `--no-prompt` is exposed to shell hooks as an environment signal. `-PlanOnly` remains a read-only preview. PostDown requires typed ARM absence for the exact bound resource group and runtime before external cleanup. If Azure is removed before external cleanup is declined or blocked, receipts remain. Recover in an interactive terminal with the original anchors: `./scripts/Run-AzdPostDown.ps1 -EnvironmentName <original-environment> -TenantId <original-tenant> -SubscriptionId <original-subscription> -InteractiveConsent`. This can select a fresh normal-browser login if needed, then separately asks approval for the fresh cleanup plan. Deliberate noninteractive cleanup remains supported with a matching Graph SDK context and a fresh exact `-ApprovedPlanHash`; the parent shell's context is not transferred and the reviewed scope union is unchanged.


## Select assessment and optional capabilities

- The wizard asks for **Full [Y/n]**; Yes or Enter selects Full, No selects Minimal.
- An existing `Extended` setting retains its legacy permission set. It is never reinterpreted as Full.
- Mail requires the separate `IncludeMailSend` switch or `INCLUDE_MAIL_SEND=true`; a recipient alone does not authorize `Mail.Send`.
- Report-setting changes require the separate `IncludeReportSettingsWrite` switch or `INCLUDE_REPORT_SETTINGS_WRITE=true`.
- Capability settings describe desired access. They do not approve any grant or consent expansion.

Hosted managed-identity runners receive only the selected, reviewed application roles and workload access. They do not grant permissions or use the operator setup client.

## Review, then apply

Except for the explicitly selected Automation preserve-access upgrade path described below, a direct `Setup-PostDeploy.ps1` or `Run-AzdPostProvision.ps1` invocation is plan-only unless `-Apply` or `-InteractiveConsent` is supplied. Plan-only setup reads the selected authorities but does not upload runtime files, change applications, grant permissions, or record setup receipts.

For example, in PowerShell after the administrator has bootstrapped the client:

```powershell
$target = @{
    EnvironmentName = '<selected-environment>'
    SubscriptionId = '<selected-subscription-id>'
    TenantId = '<selected-tenant-id>'
    ResourceGroupName = '<deployed-resource-group>'
    PermissionProfile = 'Full'
}
$plan = ./scripts/Setup-PostDeploy.ps1 @target
$plan | ConvertTo-Json -Depth 100
# Review the exact tenant, identities, targets, scopes, configuration, and changes.
./scripts/Setup-PostDeploy.ps1 @target -Apply -ApprovedPlanHash $plan.planHash
```

The plan binds the canonical Graph plan hash and manifest hash, selected client/account, managed identity, storage reader, requested Exchange/Teams/Azure roles, each Azure scope, and the web application's app/group/redirect/settings/delegated-consent changes. Existing grants are preserved. New access is shown by category. No application or security group is selected from ambiguous search results.

Apply rebuilds the plan from fresh reads before the first write. A changed role, target, optional capability, configuration, grant state, or manifest invalidates the old hash. Review the new plan instead of automatically approving it. The Graph grant script independently verifies its own current plan hash before applying missing application roles.

Normal `azd` postprovision uses `-InteractiveConsent`: it displays the plan and asks a default-No approval question before any setup access expansion. It never persists approval for a future version. Noninteractive runs require an existing verified session plus an exact reviewed `-ApprovedPlanHash`; interactive mode in CI fails closed. Permission changes may partially succeed if a later service call fails. Rerun the read-only plan, inspect current state, and approve the remaining exact delta. Never reuse an old hash blindly.

Selected Exchange access requires an installed, reviewed `ExchangeOnlineManagement` module and readable Exchange service-principal/RBAC inventory. Missing modules, denied reads, malformed responses, pagination that cannot establish complete inventory, and ambiguous identities stop access planning. There is no grant-after-failed-read or skip-and-continue fallback.

## Existing Automation upgrades

`AUTOMATION_UPGRADE_PRESERVE_ACCESS=true` retains the previously reviewed runtime-only path. It performs no Graph session initialization, consent planning, grants, or Easy Auth changes. Its existing account/principal/schedule ownership receipts, exact target validation, published/local content checks, and final runtime readbacks remain required. This mode does not opt into Full permissions. Change access only through a separate reviewed setup plan.

## Validation boundary

The canonical Graph application-role apply path reads back each new assignment. Other setup categories retain response-based success without terminal state readback; a successful storage/Azure RBAC, Exchange, Teams, or Easy Auth response is not proof of propagation or effective access. Inspect the resulting workload state and runtime evidence separately.

Repository tests exercise these paths with offline fixtures. They do not create an app, sign in, deploy infrastructure, grant tenant access, send mail, or prove a native Maester assessment. Live bootstrap, consent, workload setup, and deployment validation remain separate authorized operator actions.
