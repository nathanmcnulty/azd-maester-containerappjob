'use strict';

const fs = require('node:fs');
const { prepareReportViewer } = require('./prepare.cjs');
const { sha256, writeBundle } = require('./vendor/prepare.cjs');

function readApprovedFile(file, limit) {
  const fd = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW ?? 0));
  try {
    const info = fs.fstatSync(fd);
    if (!info.isFile() || info.size < 1 || info.size > limit) throw new Error('Invalid artifact input file.');
    const bytes = Buffer.alloc(info.size + 1);
    let used = 0;
    while (used < bytes.length) {
      const count = fs.readSync(fd, bytes, used, bytes.length - used);
      if (count === 0) break;
      used += count;
    }
    if (used !== info.size) throw new Error('Artifact input changed while reading.');
    return bytes.subarray(0, used);
  } finally {
    fs.closeSync(fd);
  }
}

function json(bytes) {
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
  } catch {
    throw new Error('Invalid publisher JSON.');
  }
}

try {
  const request = json(fs.readFileSync(0));
  const approvalBytes = readApprovedFile(request.approvalPath, 64 * 1024);
  if (sha256(approvalBytes) !== request.approvalSha256) throw new Error('Publisher approval SHA-256 does not match.');
  const bundle = prepareReportViewer({
    selection: request.selection,
    host: request.host,
    approval: json(approvalBytes),
    projectionBytes: readApprovedFile(request.projectionPath, 256 * 1024),
  });
  writeBundle(request.outputDirectory, bundle);
  process.stdout.write(JSON.stringify({ state: 'prepared-not-published', manifestSha256: bundle.manifestSha256 }) + '\n');
} catch (error) {
  process.stderr.write(error.message + '\n');
  process.exitCode = 1;
}
