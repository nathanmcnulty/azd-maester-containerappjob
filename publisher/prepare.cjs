'use strict';

const { isDeepStrictEqual } = require('node:util');
const reference = require('./vendor/prepare.cjs');
const pin = require('./reference-lock.json');

const VIEWERS = ['INCLUDE_WEB_APP', 'INCLUDE_CONTAINER_WEB_APP', 'INCLUDE_STATIC_WEB_APP'];

function viewerMode(selection = {}) {
  if (!selection || typeof selection !== 'object' || Array.isArray(selection) ||
      Object.keys(selection).some(key => !VIEWERS.includes(key))) {
    throw new Error('Invalid viewer selection.');
  }
  const active = VIEWERS.filter(key => {
    if (!Object.hasOwn(selection, key)) return false;
    if (selection[key] !== 'true' && selection[key] !== 'false') {
      throw new Error('Viewer flags must be true or false.');
    }
    return selection[key] === 'true';
  });
  if (active.length > 1) throw new Error('Select only one report viewer.');
  return active[0] ?? null;
}

// A separate, trusted publisher supplies the host binding and pre-reviewed
// approval. The report projection cannot select a target, policy or viewer.
function prepareReportViewer({ selection, host, approval, projectionBytes }) {
  if (viewerMode(selection) !== 'INCLUDE_STATIC_WEB_APP') {
    throw new Error('The Static Web Apps publisher has not been selected.');
  }
  if (!host || typeof approval?.target?.siteResourceId !== 'string' ||
      host.tenantId !== approval.target.tenantId ||
      host.subscriptionId !== approval.target.siteResourceId.split('/')[2] ||
      host.environmentName !== approval.target.solutionEnvironmentId ||
      !isDeepStrictEqual(approval.sourceHashes, pin.files) ||
      !isDeepStrictEqual(reference.sourceHashes(), pin.files)) {
    throw new Error('The report viewer does not match the reviewed host and source.');
  }
  return reference.prepareBundle(projectionBytes, approval);
}

module.exports = { prepareReportViewer, viewerMode };
