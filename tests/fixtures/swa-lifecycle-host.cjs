'use strict';

// Process boundary for the maintained offline host with a filesystem-only provider.
const fs = require('node:fs');
const path = require('node:path');
const { isDeepStrictEqual } = require('node:util');
const { startOfflineChange, reopenOfflineChange } = require('../../publisher/offline-lifecycle.cjs');

const [root, action] = process.argv.slice(2);
const read = name => JSON.parse(fs.readFileSync(path.join(root, `${name}.json`), 'utf8'));
const write = (name, document) => fs.writeFileSync(path.join(root, `${name}.json`), JSON.stringify(document));
const { approval, mode, rollbackDirectory } = read('scenario');
const journalRoot = path.join(root, 'journal');
const provider = {
  readSite(target) {
    try {
      return read('site');
    } catch (error) {
      if (error.code !== 'ENOENT' || !isDeepStrictEqual(target, approval.expected.target)) throw error;
      return { target, status: 'absent', state: null };
    }
  },
  readPreservedInventory() { return read('inventory'); },
  readOutcome() { return read('outcome'); },
  apply(intent) {
    const journal = path.join(journalRoot, fs.readdirSync(journalRoot)[0], 'intent.json');
    if (!isDeepStrictEqual(JSON.parse(fs.readFileSync(journal, 'utf8')), intent)) {
      throw new Error('Dispatch preceded the durable intent.');
    }
    fs.appendFileSync(path.join(root, 'dispatches'), `${intent.operationId}\n`);
    if (mode === 'before-write') throw new Error('Provider connection interrupted.');
    const target = intent.before.target;
    let evidence = { target, outcome: 'applied', operationId: intent.operationId };
    if (intent.kind === 'cleanup') {
      fs.unlinkSync(path.join(root, 'site.json'));
    } else if (intent.kind === 'rollback') {
      const state = { ...intent.after, deploymentId: 'provider-assigned-deployment' };
      write('site', { target, status: 'present', state });
      evidence = { ...evidence, servedArtifactSha256: state.artifactSha256, routePolicy: 'verified' };
    } else {
      write('site', { target, status: 'present', state: intent.after });
      evidence = { ...evidence, oldCredential: 'denied', replacementCredential: 'accepted' };
    }
    if (mode === 'lost-ack') process.exit(71);
    write('outcome', evidence);
  },
};

try {
  const outcome = action === 'start'
    ? startOfflineChange({ journalRoot, approval, rollbackDirectory, provider })
    : reopenOfflineChange({ journalRoot, target: approval.expected.target, provider });
  process.stdout.write(`${outcome}\n`);
} catch (error) {
  process.stderr.write(`${error.message}\n`);
  process.exitCode = 1;
}
