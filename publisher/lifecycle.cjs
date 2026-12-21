'use strict';

const { isDeepStrictEqual } = require('node:util');
const { jsonBytes, sha256, verifyBundle } = require('./vendor/prepare.cjs');

const HASH = /^[0-9a-f]{64}$/;
const GUID = /^(?!00000000-0000-0000-0000-000000000000$)[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const within = (value, start, end) => Number.isSafeInteger(value) && value >= start && value <= end;
const isHash = value => typeof value === 'string' && HASH.test(value);
const isId = value => typeof value === 'string' && GUID.test(value);
const isDeploymentId = value => typeof value === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(value);

function reject() {
  throw new Error('SWA publisher lifecycle contract rejected.');
}

function exactKeys(value, keys) {
  return value != null && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === keys.length && keys.every(key => Object.hasOwn(value, key));
}

function validTarget(target) {
  return exactKeys(target, ['tenantId', 'siteResourceId', 'environment', 'solutionEnvironmentId',
    'applicationClientId', 'federatedIdentityClientId']) &&
    isId(target.tenantId) && target.environment === 'production' &&
    typeof target.solutionEnvironmentId === 'string' &&
    /^[a-z0-9][a-z0-9_-]{0,63}$/i.test(target.solutionEnvironmentId) &&
    isId(target.applicationClientId) && isId(target.federatedIdentityClientId) &&
    target.applicationClientId !== target.federatedIdentityClientId &&
    typeof target.siteResourceId === 'string' &&
    /^\/subscriptions\/[^/]+\/resourceGroups\/[a-z0-9_-]{1,90}\/providers\/Microsoft\.Web\/staticSites\/[a-z0-9][a-z0-9-]{0,59}$/i.test(target.siteResourceId) &&
    isId(target.siteResourceId.split('/')[2]);
}

function validState(state) {
  return exactKeys(state, ['target', 'ownership', 'ownerId', 'generation', 'artifactSha256',
    'authorizationSha256', 'credentialEpoch', 'deploymentId']) &&
    validTarget(state.target) && state.ownership === 'created' && isId(state.ownerId) &&
    within(state.generation, 1, Number.MAX_SAFE_INTEGER) &&
    within(state.credentialEpoch, 1, Number.MAX_SAFE_INTEGER) &&
    isHash(state.artifactSha256) && isHash(state.authorizationSha256) && isDeploymentId(state.deploymentId);
}

// Evaluate measured observations from the trusted test harness. A mapper
// denying a fresh login does not prove an already-issued session was revoked.
function acceptRevocation(approval, evidence) {
  if (!approval || !evidence || !validTarget(approval.target) ||
      !isDeepStrictEqual(approval.target, evidence.target) ||
      !isId(approval.subjectId) || approval.subjectId !== evidence.subjectId ||
      !isHash(approval.artifactSha256) || approval.artifactSha256 !== evidence.artifactSha256 ||
      !within(approval.maxDelayMs, 1, Number.MAX_SAFE_INTEGER) ||
      !within(evidence.revokedAt, 1, Number.MAX_SAFE_INTEGER - approval.maxDelayMs)) return false;

  const deadline = evidence.revokedAt + approval.maxDelayMs;
  return evidence.role === 'Report.Reader' && evidence.before === 'allowed' &&
    within(evidence.beforeAt, 0, evidence.revokedAt - 1) &&
    evidence.existingSession === 'denied' && evidence.freshSession === 'denied' &&
    within(evidence.existingSessionAt, evidence.revokedAt, deadline) &&
    within(evidence.freshSessionAt, evidence.revokedAt, deadline);
}

function authorizationDigest(manifest) {
  const authorizationFiles = manifest.files
    .filter(file => file.path !== 'app/index.html')
    .map(file => [file.path, file.sha256])
    .sort(([left], [right]) => left < right ? -1 : left > right ? 1 : 0);
  return sha256(jsonBytes(authorizationFiles));
}

// Plan under the publisher's exact site/environment lease, against fresh
// trusted provider readback. Persist the returned intent before dispatch.
// This module never acquires permissions, retrieves a credential, or sends a write.
function planChange(approval, observed, rollbackDirectory, pending = null) {
  if (pending !== null || !approval || !validState(approval.expected) || !isDeepStrictEqual(approval.expected, observed) ||
      !isId(approval.operationId) || approval.operationId === observed.deploymentId) reject();

  if (approval.kind === 'credential-reset') {
    if (rollbackDirectory !== undefined || Object.hasOwn(approval, 'rollback') ||
        observed.credentialEpoch === Number.MAX_SAFE_INTEGER) reject();
    return structuredClone({
      kind: approval.kind, operationId: approval.operationId, before: observed,
      after: { ...observed, credentialEpoch: observed.credentialEpoch + 1 },
    });
  }

  if (approval.kind === 'cleanup') {
    if (rollbackDirectory !== undefined || Object.hasOwn(approval, 'rollback') ||
        !isHash(approval.preservedInventorySha256)) reject();
    return structuredClone({
      kind: approval.kind, operationId: approval.operationId, before: observed,
      preservedInventorySha256: approval.preservedInventorySha256,
    });
  }

  const prior = approval.rollback;
  if (approval.kind !== 'rollback' || typeof rollbackDirectory !== 'string' ||
      observed.generation === Number.MAX_SAFE_INTEGER ||
      !prior || !isDeepStrictEqual(prior.target, observed.target) ||
      prior.ownerId !== observed.ownerId || prior.ownership !== 'created' ||
      !within(prior.generation, 1, observed.generation - 1) ||
      !isHash(prior.artifactSha256) || prior.artifactSha256 === observed.artifactSha256 ||
      prior.authorizationSha256 !== observed.authorizationSha256) reject();

  const artifact = verifyBundle(rollbackDirectory, prior.artifactSha256);
  if (!isDeepStrictEqual(artifact.target, observed.target) ||
      artifact.projection?.generation !== prior.generation ||
      authorizationDigest(artifact) !== observed.authorizationSha256) reject();

  // The provider assigns the deployment identity. The local intent nonce is
  // evidence correlation only and must not be accepted as a deployment ID.
  const { deploymentId, ...stable } = observed;
  return structuredClone({
    kind: approval.kind, operationId: approval.operationId, before: observed,
    after: { ...stable, generation: observed.generation + 1, artifactSha256: prior.artifactSha256 },
  });
}

// Unknown, partial, or contradictory results retain the durable intent. A
// caller cannot infer nonexecution from an unchanged readback or a timeout.
function reconcileChange(intent, proof) {
  if (!intent || !proof || proof.operationId !== intent.operationId) return 'uncertain';
  if (proof.outcome === 'not-applied' && isDeepStrictEqual(proof.state, intent.before)) return 'not-applied';
  if (proof.outcome !== 'applied') return 'uncertain';
  if (intent.kind === 'credential-reset' && isDeepStrictEqual(proof.state, intent.after) &&
      proof.oldCredential === 'denied' && proof.replacementCredential === 'accepted') return 'confirmed';
  if (intent.kind === 'cleanup' && proof.state === null && proof.siteAbsent === true &&
      isDeepStrictEqual(proof.target, intent.before.target) &&
      proof.preservedInventorySha256 === intent.preservedInventorySha256) return 'confirmed';
  if (intent.kind === 'rollback' && validState(proof.state)) {
    const { deploymentId, ...stable } = proof.state;
    if (deploymentId !== intent.before.deploymentId && deploymentId !== intent.operationId &&
        isDeepStrictEqual(stable, intent.after) && proof.servedArtifactSha256 === intent.after.artifactSha256 &&
        proof.routePolicy === 'verified') return 'confirmed';
  }
  return 'uncertain';
}

module.exports = { acceptRevocation, authorizationDigest, planChange, reconcileChange };
