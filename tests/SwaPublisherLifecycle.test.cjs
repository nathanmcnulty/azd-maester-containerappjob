'use strict';
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { preservedInventoryDigest } = require('../publisher/offline-lifecycle.cjs');
const { authorizationDigest } = require('../publisher/lifecycle.cjs');
const { configFor, jsonBytes, sha256, verifyBundle } = require('../publisher/vendor/prepare.cjs');
const pin = require('../publisher/reference-lock.json');

const id = digit => `${digit.repeat(8)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(12)}`;
const scope = `/subscriptions/${id('2')}/resourceGroups/rg-fixture/providers/Microsoft.Web/staticSites`;
const target = {
  tenantId: id('1'), siteResourceId: `${scope}/owned`, environment: 'production',
  solutionEnvironmentId: 'fixture', applicationClientId: id('3'), federatedIdentityClientId: id('4'),
};
const current = {
  target, ownership: 'created', ownerId: id('6'), generation: 2, credentialEpoch: 3,
  artifactSha256: 'a'.repeat(64), authorizationSha256: 'b'.repeat(64), deploymentId: 'current-deployment',
};
const inventory = [
  { id: `${scope}/adopted`, ownership: 'adopted' },
  { id: `${scope}/shared`, ownership: 'shared' },
];
const operationId = id('8');
const cleanup = {
  kind: 'cleanup', operationId, expected: current, preservedInventorySha256: preservedInventoryDigest(inventory),
};

function fixture(t, options) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'caj-swa-lifecycle-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const write = (name, data) => fs.writeFileSync(path.join(root, `${name}.json`), JSON.stringify(data));
  write('scenario', options);
  write('site', { target, status: 'present', state: options.approval.expected });
  write('inventory', inventory);
  write('outcome', null);
  fs.mkdirSync(path.join(root, 'journal'));
  function run(action) {
    const result = spawnSync(process.execPath, [path.join(__dirname, 'fixtures/swa-lifecycle-host.cjs'), root, action], { encoding: 'utf8' });
    assert.ifError(result.error);
    return result;
  }
  return { root, write, run, dispatches: () => fs.readFileSync(path.join(root, 'dispatches'), 'utf8') };
}

function outcome(fixture, action, expected) {
  const result = fixture.run(action);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), expected);
}

test('cleanup reopens after process death, refuses replay, and requires independent site and inventory reads', t => {
  const f = fixture(t, { approval: cleanup, mode: 'lost-ack' });
  assert.equal(f.run('start').status, 71);
  assert.equal(fs.existsSync(path.join(f.root, 'site.json')), false);
  const duplicate = f.run('start');
  assert.equal(duplicate.status, 1);
  assert.match(duplicate.stderr, /journal already exists/);
  f.write('scenario', { approval: { ...cleanup, operationId: id('9') } });
  assert.match(f.run('start').stderr, /journal already exists/);
  const alias = { ...target, siteResourceId: target.siteResourceId.toUpperCase() };
  f.write('scenario', { approval: { ...cleanup, expected: { ...current, target: alias } } });
  assert.match(f.run('start').stderr, /journal already exists/);
  f.write('scenario', { approval: cleanup });
  outcome(f, 'reopen', 'uncertain');

  // An acknowledgement cannot stand in for either independent read.
  f.write('outcome', { target, operationId, outcome: 'applied', siteAbsent: true,
    preservedInventorySha256: cleanup.preservedInventorySha256 });
  f.write('site', { target, status: 'present', state: current });
  outcome(f, 'reopen', 'uncertain');
  f.write('site', { target: { ...target, siteResourceId: `${scope}/other` }, status: 'absent', state: null });
  outcome(f, 'reopen', 'uncertain');
  fs.unlinkSync(path.join(f.root, 'site.json'));
  f.write('inventory', [inventory[0]]);
  outcome(f, 'reopen', 'uncertain');
  f.write('inventory', [...inventory].reverse());
  outcome(f, 'reopen', 'confirmed');
  outcome(f, 'reopen', 'confirmed');
  assert.equal(f.dispatches(), `${operationId}\n`);
  const [journal] = fs.readdirSync(path.join(f.root, 'journal'));
  assert.deepEqual(fs.readdirSync(path.join(f.root, 'journal', journal)).sort(), ['intent.json', 'resolution.json']);
});

test('cleanup with missing inventory refuses before dispatch, and unchanged state alone cannot resolve an uncertain call', t => {
  const f = fixture(t, { approval: cleanup, mode: 'before-write' });
  f.write('inventory', [inventory[0]]);
  const rejected = f.run('start');
  assert.equal(rejected.status, 1);
  assert.match(rejected.stderr, /inventory changed/);
  assert.deepEqual(fs.readdirSync(path.join(f.root, 'journal')), []);
  f.write('inventory', inventory);
  outcome(f, 'start', 'uncertain');
  outcome(f, 'reopen', 'uncertain');
  f.write('outcome', { target, operationId, outcome: 'not-applied' });
  outcome(f, 'reopen', 'not-applied');
  assert.equal(f.dispatches(), `${operationId}\n`);
});

test('credential reset confirms its separate readback through the host', t => {
  const f = fixture(t, { approval: { kind: 'credential-reset', operationId, expected: current } });
  outcome(f, 'start', 'confirmed');
  outcome(f, 'reopen', 'confirmed');
  assert.equal(f.dispatches(), `${operationId}\n`);
});

test('rollback restores an actual approved bundle with an independently assigned deployment identity', t => {
  const f = fixture(t, { approval: cleanup });
  const projection = jsonBytes({ schemaVersion: '1.0', tenantId: target.tenantId, environmentId: 'fixture',
    runId: 'earlier', generation: 1, title: 'Earlier fixture', sections: [] });
  const approval = {
    schemaVersion: '1.0', target, sourceHashes: pin.files,
    configSha256: sha256(jsonBytes(configFor(target.tenantId))),
    policySha256: sha256(jsonBytes({ tenantId: target.tenantId, appRole: 'Report.Reader', siteRole: 'report_reader' })),
    projection: { byteLength: projection.length, sha256: sha256(projection), runId: 'earlier', generation: 1 },
    previous: { generation: 0, artifactSha256: null },
  };
  const rollbackDirectory = path.join(f.root, 'bundle');
  const approvalPath = path.join(f.root, 'approval.json');
  const projectionPath = path.join(f.root, 'projection.json');
  const approvalBytes = jsonBytes(approval);
  fs.writeFileSync(approvalPath, approvalBytes);
  fs.writeFileSync(projectionPath, projection);
  fs.writeFileSync(path.join(f.root, 'azd'),
    '#!/bin/sh\n[ "$1:$2" = "env:get-values" ] || exit 3\nprintf "%s\\n" "$CAJ_LIFECYCLE_AZD_VALUES"\n', { mode: 0o700 });
  const prepared = spawnSync('pwsh', ['-NoProfile', '-File', path.join(__dirname, '../publisher/Prepare-MaesterSwaArtifact.ps1'),
    '-EnvironmentName', 'fixture', '-TenantId', target.tenantId, '-SubscriptionId', id('2'), '-ResourceGroupName', 'rg-fixture',
    '-ApprovalPath', approvalPath, '-ApprovalSha256', sha256(approvalBytes), '-ProjectionPath', projectionPath,
    '-OutputDirectory', rollbackDirectory], {
    encoding: 'utf8',
    env: { ...process.env, AZURE_ENV_NAME: 'fixture', PATH: f.root + path.delimiter + process.env.PATH,
      CAJ_LIFECYCLE_AZD_VALUES: JSON.stringify({ AZURE_ENV_NAME: 'fixture', AZURE_SUBSCRIPTION_ID: id('2'),
        AZURE_TENANT_ID: target.tenantId, AZURE_RESOURCE_GROUP: 'rg-fixture', INCLUDE_STATIC_WEB_APP: 'true' }) },
  });
  assert.ifError(prepared.error);
  assert.equal(prepared.status, 0, prepared.stderr);
  const { manifestSha256 } = JSON.parse(prepared.stdout);
  const authorizationSha256 = authorizationDigest(verifyBundle(rollbackDirectory, manifestSha256));
  const expected = { ...current, authorizationSha256 };
  f.write('site', { target, status: 'present', state: expected });
  f.write('scenario', { rollbackDirectory, approval: { kind: 'rollback', operationId, expected,
    rollback: { ...expected, generation: 1, artifactSha256: manifestSha256 } } });
  outcome(f, 'start', 'confirmed');
  outcome(f, 'reopen', 'confirmed');
  assert.equal(f.dispatches(), `${operationId}\n`);
});
