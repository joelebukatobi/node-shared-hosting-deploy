const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createServer } = require('../src/server');

let server;
let base;
let stampFile;
let noStampServer;
let noStampBase;

function listen(s) {
  return new Promise((resolve) => s.listen(0, () => resolve(`http://127.0.0.1:${s.address().port}`)));
}

before(async () => {
  stampFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'stamp-')), 'asset-version.txt');
  fs.writeFileSync(stampFile, 'abc123\n');
  server = createServer({ env: 'production', stampFile });
  base = await listen(server);

  noStampServer = createServer({ env: 'production', stampFile: path.join(os.tmpdir(), 'does-not-exist.txt') });
  noStampBase = await listen(noStampServer);
});

after(() => {
  server.close();
  noStampServer.close();
});

test('GET / answers 200', async () => {
  const res = await fetch(`${base}/`);
  assert.equal(res.status, 200);
  assert.equal((await res.json()).message, 'Hello from shared hosting');
});

test('GET /health answers 200 with JSON that names the deployed commit', async () => {
  const res = await fetch(`${base}/health`);
  const body = await res.json();
  assert.equal(res.status, 200);
  assert.equal(body.status, 'healthy');
  assert.equal(body.environment, 'production');
  assert.equal(body.build.assetVersion, 'abc123');
  assert.ok(body.uptime >= 0);
});

test('GET /health answers 503 with a JSON body when the build stamp is missing', async () => {
  const res = await fetch(`${noStampBase}/health`);
  const body = await res.json();
  assert.equal(res.status, 503);
  assert.equal(body.status, 'unhealthy');
  assert.equal(body.checks.buildStamp, 'error');
});

test('GET /dist/asset-version.txt serves the stamp as plain text', async () => {
  const res = await fetch(`${base}/dist/asset-version.txt`);
  assert.equal(res.status, 200);
  assert.equal((await res.text()).trim(), 'abc123');
});

test('GET /demo/400 answers 400 on purpose', async () => {
  const res = await fetch(`${base}/demo/400`);
  assert.equal(res.status, 400);
});

test('unknown paths answer 404 and other methods 405', async () => {
  assert.equal((await fetch(`${base}/nope`)).status, 404);
  assert.equal((await fetch(`${base}/`, { method: 'POST' })).status, 405);
});
