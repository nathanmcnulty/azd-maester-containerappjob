'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { prepareReportViewer, viewerMode } = require('../publisher/prepare.cjs');
const { acceptRevocation, authorizationDigest, planChange, reconcileChange } = require('../publisher/lifecycle.cjs');
const { configFor, jsonBytes, sha256, writeBundle, verifyBundle } = require('../publisher/vendor/prepare.cjs');
const pin = require('../publisher/reference-lock.json');

const id = digit => `${digit.repeat(8)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(12)}`;
const tenantId = id('1');
const subscriptionId = id('2');
const target = {
  tenantId, siteResourceId: `/subscriptions/${subscriptionId}/resourceGroups/rg-fixture/providers/Microsoft.Web/staticSites/fixture`,
  environment: 'production', solutionEnvironmentId: 'fixture',
  applicationClientId: id('3'), federatedIdentityClientId: id('4'),
};
const selection = { INCLUDE_STATIC_WEB_APP: 'true' };
const host = { tenantId, subscriptionId, environmentName: 'fixture' };
const policy = { tenantId, appRole: 'Report.Reader', siteRole: 'report_reader' };
const operationId = id('8');

function fixture() {
  const projection = {
    schemaVersion: '1.0', tenantId, environmentId: 'fixture', runId: 'fixture-run', generation: 1,
    title: 'Synthetic assessment', sections: [{ heading: 'Results', rows: ['<script>fixture</script>'] }],
  };
  const projectionBytes = jsonBytes(projection);
  const approval = {
    schemaVersion: '1.0', target: structuredClone(target), sourceHashes: { ...pin.files },
    configSha256: sha256(jsonBytes(configFor(tenantId))), policySha256: sha256(jsonBytes(policy)),
    projection: { byteLength: projectionBytes.length, sha256: sha256(projectionBytes), runId: 'fixture-run', generation: 1 },
    previous: { generation: 0, artifactSha256: null },
  };
  return { options: { selection, host, approval, projectionBytes }, projection };
}

function artifact(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'caj-swa-fixture-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const directory = path.join(root, 'artifact');
  const bundle = prepareReportViewer(fixture().options);
  writeBundle(directory, bundle);
  return { bundle, directory, manifest: verifyBundle(directory, bundle.manifestSha256) };
}

function accessEvidence(artifactSha256) {
  const approval = { target, subjectId: id('5'), artifactSha256, maxDelayMs: 30 };
  const evidence = {
    target, subjectId: approval.subjectId, artifactSha256, role: 'Report.Reader',
    before: 'allowed', beforeAt: 90, revokedAt: 100,
    freshSession: 'denied', freshSessionAt: 101, existingSession: 'denied', existingSessionAt: 130,
  };
  return { approval, evidence };
}

function state(authorizationSha256 = 'b'.repeat(64)) {
  return {
    target: structuredClone(target), ownership: 'created', ownerId: id('6'), generation: 2,
    artifactSha256: 'a'.repeat(64), authorizationSha256, credentialEpoch: 3, deploymentId: id('7'),
  };
}

test('viewer selection defaults off, preserves App Service and forbids overlaps', () => {
  assert.equal(viewerMode(), null);
  // Use the tracked host's existing azd parameter mapping in this regression.
  const parameters = require('../infra/main.parameters.json');
  assert.equal(parameters.parameters.includeWebAppOption.value, '${INCLUDE_WEB_APP}');
  assert.equal(viewerMode({ INCLUDE_WEB_APP: 'true' }), 'INCLUDE_WEB_APP');
  assert.equal(viewerMode({ INCLUDE_CONTAINER_WEB_APP: 'true' }), 'INCLUDE_CONTAINER_WEB_APP');
  assert.equal(viewerMode(selection), 'INCLUDE_STATIC_WEB_APP');
  for (const key of ['INCLUDE_WEB_APP', 'INCLUDE_CONTAINER_WEB_APP']) {
    assert.throws(() => viewerMode({ ...selection, [key]: 'true' }), /Select only one/);
  }
  assert.throws(() => viewerMode({ INCLUDE_STATIC_WEB_APP: 'yes' }), /true or false/);
  assert.throws(() => prepareReportViewer({ ...fixture().options, selection: {} }), /not been selected/);
});

test('binds the projection and reviewed sources to the exact host', () => {
  const { options, projection } = fixture();
  assert.throws(() => prepareReportViewer({ ...options, host: { ...host, environmentName: 'another' } }), /reviewed host/);
  assert.throws(() => prepareReportViewer({ ...options, host: { ...host, subscriptionId: id('9') } }), /reviewed host/);
  const unpinned = structuredClone(options.approval);
  unpinned.sourceHashes['prepare.cjs'] = '0'.repeat(64);
  assert.throws(() => prepareReportViewer({ ...options, approval: unpinned }), /reviewed host/);
  const bytes = jsonBytes({ ...projection, siteConfiguration: {} });
  options.approval.projection = { ...options.approval.projection, byteLength: bytes.length, sha256: sha256(bytes) };
  assert.throws(() => prepareReportViewer({ ...options, projectionBytes: bytes }), /contract rejected/);
});

test('packaged viewer escapes text and the exact callback denies missing, wrong and overage roles', async t => {
  const { bundle, directory, manifest } = artifact(t);
  assert.deepEqual(manifest.target, target);
  const html = bundle.files['app/index.html'].toString();
  assert.match(html, /&lt;script&gt;fixture&lt;\/script&gt;/);
  assert.doesNotMatch(html, /<script>/);
  const config = JSON.parse(bundle.files['app/staticwebapp.config.json']);
  assert.deepEqual(config.routes, [{ route: '/*', allowedRoles: ['report_reader'] }]);
  assert.equal(config.auth.rolesSource, '/api/GetRoles');
  assert.equal(config.navigationFallback, undefined);
  const callback = require(path.join(directory, 'api/GetRoles/index.cjs'));
  const claims = [{ typ: 'tid', val: tenantId }, { typ: 'oid', val: id('5') }];
  for (const [supplied, expected] of [
    [[...claims, { typ: 'roles', val: 'Report.Reader' }], ['report_reader']],
    [claims, []],
    [[...claims, { typ: 'roles', val: 'Report.Admin' }], []],
    [[...claims, { typ: 'roles', val: 'Report.Reader' }, { typ: 'hasgroups', val: 'true' }], []],
    [[...claims.slice(1), { typ: 'tid', val: id('9') }, { typ: 'roles', val: 'Report.Reader' }], []],
  ]) {
    const context = {};
    await callback(context, { method: 'POST', body: { identityProvider: 'aad', userId: 'fixture', claims: supplied } });
    assert.deepEqual(context.res.body, { roles: expected });
  }
});

test('revocation requires both existing and fresh sessions to be denied within the approved window', () => {
  const { approval, evidence } = accessEvidence('c'.repeat(64));
  assert.equal(acceptRevocation(approval, evidence), true);
  for (const change of [
    { existingSession: 'allowed' }, { freshSession: 'allowed' }, { existingSessionAt: 131 },
    { freshSessionAt: 99 }, { beforeAt: 100 }, { before: 'denied' },
    { artifactSha256: 'd'.repeat(64) }, { subjectId: id('9') }, { target: { ...target, tenantId: id('9') } },
  ]) assert.equal(acceptRevocation(approval, { ...evidence, ...change }), false);
});

test('reset requires owned matching readback and retains uncertainty across incomplete credential proofs', () => {
  const current = state();
  const approval = { kind: 'credential-reset', operationId, expected: current };
  const intent = planChange(approval, current);
  assert.equal(intent.after.credentialEpoch, current.credentialEpoch + 1);
  assert.deepEqual({ ...intent.after, credentialEpoch: current.credentialEpoch }, current);
  assert.throws(() => planChange(approval, current, undefined, intent), /rejected/);
  assert.throws(() => planChange(approval, { ...current, credentialEpoch: 4 }), /rejected/);
  assert.throws(() => planChange({ ...approval, expected: { ...current, ownership: 'adopted' } }, current), /rejected/);
  const proof = { operationId, outcome: 'applied', state: intent.after,
    oldCredential: 'denied', replacementCredential: 'accepted' };
  assert.equal(reconcileChange(intent, { ...proof, oldCredential: 'accepted' }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, replacementCredential: 'unknown' }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, state: { ...intent.after, artifactSha256: '0'.repeat(64) } }), 'uncertain');
  assert.equal(reconcileChange(intent, { operationId, outcome: 'unknown', state: current }), 'uncertain');
  assert.equal(reconcileChange(intent, { operationId, outcome: 'not-applied', state: current }), 'not-applied');
  assert.equal(reconcileChange(intent, proof), 'confirmed');
});

test('rollback verifies an exact owned earlier artifact and preserves authorization and credential epoch', t => {
  const { bundle, directory, manifest } = artifact(t);
  const current = state(authorizationDigest(manifest));
  const rollback = {
    target, ownerId: current.ownerId, ownership: 'created', generation: 1,
    artifactSha256: bundle.manifestSha256, authorizationSha256: current.authorizationSha256,
  };
  const approval = { kind: 'rollback', operationId, expected: current, rollback };
  const intent = planChange(approval, current, directory);
  assert.equal(intent.after.generation, 3);
  assert.equal(intent.after.credentialEpoch, current.credentialEpoch);
  assert.equal(intent.after.authorizationSha256, current.authorizationSha256);
  assert.equal(intent.after.artifactSha256, bundle.manifestSha256);
  for (const change of [
    { ownership: 'shared' }, { ownerId: id('9') }, { generation: 2 },
    { target: { ...target, solutionEnvironmentId: 'another' } },
    { authorizationSha256: 'e'.repeat(64) },
  ]) assert.throws(() => planChange({ ...approval, rollback: { ...rollback, ...change } }, current, directory), /rejected/);
  const fakePolicyState = { ...current, authorizationSha256: 'f'.repeat(64) };
  assert.throws(() => planChange({ ...approval, expected: fakePolicyState,
    rollback: { ...rollback, authorizationSha256: fakePolicyState.authorizationSha256 } }, fakePolicyState, directory), /rejected/);
  const proof = { operationId, outcome: 'applied', state: { ...intent.after, deploymentId: 'provider-deployment-9' },
    servedArtifactSha256: bundle.manifestSha256, routePolicy: 'verified' };
  assert.equal(reconcileChange(intent, { ...proof, routePolicy: 'unknown' }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, operationId: id('9') }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, state: { ...proof.state, deploymentId: operationId } }), 'uncertain');
  assert.equal(reconcileChange(intent, proof), 'confirmed');
  fs.appendFileSync(path.join(directory, 'app/index.html'), 'tampered');
  assert.throws(() => planChange(approval, current, directory), /contract rejected/);
});

test('cleanup is exact-site only and requires preserved adopted and shared inventory readback', () => {
  const current = state();
  const approval = { kind: 'cleanup', operationId, expected: current, preservedInventorySha256: 'd'.repeat(64) };
  const intent = planChange(approval, current);
  const proof = {
    operationId, outcome: 'applied', state: null, target,
    siteAbsent: true, preservedInventorySha256: approval.preservedInventorySha256,
  };
  assert.equal(reconcileChange(intent, proof), 'confirmed');
  assert.equal(reconcileChange(intent, { ...proof, target: { ...target, solutionEnvironmentId: 'another' } }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, preservedInventorySha256: 'e'.repeat(64) }), 'uncertain');
  assert.equal(reconcileChange(intent, { ...proof, siteAbsent: false }), 'uncertain');
  const adopted = { ...current, ownership: 'adopted' };
  assert.throws(() => planChange({ ...approval, expected: adopted }, adopted), /rejected/);
});

test('the actual azd-bound preparation command writes only an approved local artifact', t => {
  const { spawnSync } = require('node:child_process');
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'caj-swa-entry-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const { options } = fixture();
  const approvalPath = path.join(root, 'approval.json');
  const projectionPath = path.join(root, 'projection.json');
  const outputPath = path.join(root, 'artifact');
  const approvalBytes = jsonBytes(options.approval);
  fs.writeFileSync(approvalPath, approvalBytes);
  fs.writeFileSync(projectionPath, options.projectionBytes);
  fs.writeFileSync(path.join(root, 'azd'), '#!/bin/sh\n[ "$1:$2" = "env:get-values" ] || exit 3\nif [ "$3" = -e ]; then printf "%s\\n" "$CAJ_SWA_SELECTED_VALUES"; else printf "%s\\n" "$CAJ_SWA_DEFAULT_VALUES"; fi\n', { mode: 0o700 });

  const script = path.resolve(__dirname, '../publisher/Prepare-MaesterSwaArtifact.ps1');
  const selected = {
    AZURE_ENV_NAME: host.environmentName,
    AZURE_SUBSCRIPTION_ID: host.subscriptionId,
    AZURE_TENANT_ID: host.tenantId,
    AZURE_RESOURCE_GROUP: 'rg-fixture',
    INCLUDE_STATIC_WEB_APP: 'true',
  };
  function run(values, approvalSha256 = sha256(approvalBytes), defaultValues = values) {
    return spawnSync('pwsh', ['-NoProfile', '-File', script,
      '-EnvironmentName', host.environmentName, '-TenantId', host.tenantId, '-SubscriptionId', host.subscriptionId,
      '-ResourceGroupName', 'rg-fixture', '-ApprovalPath', approvalPath, '-ApprovalSha256', approvalSha256,
      '-ProjectionPath', projectionPath, '-OutputDirectory', outputPath], {
      encoding: 'utf8',
      env: { ...process.env, AZURE_ENV_NAME: host.environmentName, PATH: root + path.delimiter + process.env.PATH,
        CAJ_SWA_SELECTED_VALUES: JSON.stringify(values), CAJ_SWA_DEFAULT_VALUES: JSON.stringify(defaultValues) },
    });
  }

  for (const [values, digest] of [
    [{ ...selected, INCLUDE_STATIC_WEB_APP: 'false' }, undefined],
    [{ ...selected, WEB_APP_ENABLED: 'true' }, undefined],
    [{ ...selected, INCLUDE_CONTAINER_WEB_APP: 'true' }, undefined],
    [{ ...selected, AZURE_TENANT_ID: id('9') }, undefined],
    [selected, '0'.repeat(64)],
  ]) {
    const denied = run(values, digest);
    assert.ifError(denied.error);
    assert.notEqual(denied.status, 0);
    assert.equal(fs.existsSync(outputPath), false);
  }

  for (const field of ['AZURE_ENV_NAME', 'AZURE_SUBSCRIPTION_ID', 'AZURE_TENANT_ID']) {
    for (const value of [[], [selected[field]], false, undefined, 'wrong-binding']) {
      const invalid = { ...selected, [field]: value };
      for (const [label, scoped, defaults] of [['selected', invalid, selected], ['default', selected, invalid]]) {
        const attempt = run(scoped, undefined, defaults);
        assert.ifError(attempt.error);
        assert.notEqual(attempt.status, 0, `${label} ${field} accepted ${JSON.stringify(value)}`);
        assert.equal(fs.existsSync(outputPath), false);
      }
    }
  }

  const accepted = run({ ...selected, UNUSED_SECRET: 'fixture-unused-secret' });
  assert.ifError(accepted.error);
  assert.equal(accepted.status, 0, accepted.stderr);
  assert.doesNotMatch(accepted.stdout, /fixture-unused-secret/);
  const receipt = JSON.parse(accepted.stdout);
  assert.equal(receipt.state, 'prepared-not-published');
  assert.deepEqual(verifyBundle(outputPath, receipt.manifestSha256).target, target);
  const replay = run(selected);
  assert.notEqual(replay.status, 0);
  assert.deepEqual(verifyBundle(outputPath, receipt.manifestSha256).target, target);
});
