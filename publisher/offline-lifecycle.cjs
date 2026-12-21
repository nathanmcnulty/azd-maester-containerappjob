'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { isDeepStrictEqual } = require('node:util');
const { planChange, reconcileChange } = require('./lifecycle.cjs');
const { jsonBytes, sha256 } = require('./vendor/prepare.cjs');

const INTENT = 'intent.json';
const RESOLUTION = 'resolution.json';

function syncDirectory(directory) {
  const descriptor = fs.openSync(directory, 'r');
  try { fs.fsyncSync(descriptor); } finally { fs.closeSync(descriptor); }
}

function publish(directory, name, document) {
  const temporary = path.join(directory, `.${randomUUID()}.tmp`);
  const descriptor = fs.openSync(temporary, 'wx', 0o600);
  try {
    try {
      fs.writeFileSync(descriptor, jsonBytes(document));
      fs.fsyncSync(descriptor);
    } finally {
      fs.closeSync(descriptor);
    }
    // The final name is visible only after the complete record is durable.
    // Linking never replaces an existing record, including concurrent reopen.
    fs.linkSync(temporary, path.join(directory, name));
    syncDirectory(directory);
  } finally {
    fs.unlinkSync(temporary);
  }
}

function read(directory, name) {
  return JSON.parse(fs.readFileSync(path.join(directory, name), 'utf8'));
}

function preservedInventoryDigest(entries) {
  if (!Array.isArray(entries) || entries.some(entry => !entry ||
    typeof entry.id !== 'string' || !entry.id.startsWith('/subscriptions/') ||
    /[\u0000-\u0020\u007f]/.test(entry.id) || !['adopted', 'shared'].includes(entry.ownership))) {
    throw new Error('Preserved inventory could not be verified.');
  }
  const ordered = entries.map(({ id, ownership }) => [id.toLowerCase(), ownership]);
  ordered.sort(([left], [right]) => left < right ? -1 : left > right ? 1 : 0);
  if (new Set(ordered.map(([id]) => id)).size !== ordered.length) {
    throw new Error('Preserved inventory contains ambiguous identities.');
  }
  return sha256(jsonBytes(ordered));
}

function readSite(provider, target) {
  const observed = provider.readSite(target);
  if (!isDeepStrictEqual(observed?.target, target)) throw new Error('Site readback target changed.');
  if (observed.status === 'present' && isDeepStrictEqual(observed.state?.target, target)) return observed.state;
  if (observed.status === 'absent' && observed.state === null) return null;
  throw new Error('Site state could not be verified.');
}

function siteJournal(journalRoot, target) {
  // The physical ARM site is the lease key. Changes to environment, operation,
  // owner or ARM ID casing cannot select another journal for the same site.
  return path.join(journalRoot, sha256(Buffer.from(target.siteResourceId.toLowerCase())));
}

function startOfflineChange({ journalRoot, approval, rollbackDirectory, provider }) {
  const target = approval.expected.target;
  const directory = siteJournal(journalRoot, target);
  if (fs.existsSync(directory)) throw new Error('Lifecycle journal already exists. Reopen it to reconcile.');
  const observed = readSite(provider, target);
  const intent = planChange(approval, observed, rollbackDirectory);
  if (intent.kind === 'cleanup' &&
      preservedInventoryDigest(provider.readPreservedInventory(target)) !== intent.preservedInventorySha256) {
    throw new Error('Preserved inventory changed before cleanup.');
  }

  // Reserving the directory is exclusive. A crash before completing the intent
  // leaves a fenced directory and never permits a provider dispatch on retry.
  fs.mkdirSync(directory, { mode: 0o700 });
  syncDirectory(path.dirname(directory));
  publish(directory, INTENT, intent);
  try {
    provider.apply(structuredClone(intent));
  } catch {
    return 'uncertain';
  }
  return reopenOfflineChange({ journalRoot, target, provider });
}

function reopenOfflineChange({ journalRoot, target, provider }) {
  try {
    const directory = siteJournal(journalRoot, target);
    const intent = read(directory, INTENT);
    if (!isDeepStrictEqual(intent.before.target, target)) return 'uncertain';
    const intentSha256 = sha256(jsonBytes(intent));
    const saved = path.join(directory, RESOLUTION);
    if (fs.existsSync(saved)) {
      const resolution = read(directory, RESOLUTION);
      return resolution.intentSha256 === intentSha256 &&
        ['confirmed', 'not-applied'].includes(resolution.outcome) ? resolution.outcome : 'uncertain';
    }
    const observed = provider.readOutcome(intent.operationId, target);
    if (!isDeepStrictEqual(observed?.target, target)) return 'uncertain';
    const state = readSite(provider, target);
    const proof = { ...observed, state };
    if (intent.kind === 'cleanup') {
      proof.siteAbsent = state === null;
      proof.preservedInventorySha256 = preservedInventoryDigest(provider.readPreservedInventory(target));
      if (proof.preservedInventorySha256 !== intent.preservedInventorySha256) return 'uncertain';
    }
    const outcome = reconcileChange(intent, proof);
    if (outcome !== 'uncertain') publish(directory, RESOLUTION, { intentSha256, outcome });
    return outcome;
  } catch {
    return 'uncertain';
  }
}

module.exports = { preservedInventoryDigest, reopenOfflineChange, startOfflineChange };
