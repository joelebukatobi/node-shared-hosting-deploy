const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '..');

function readBuildStamp(file) {
  try {
    return fs.readFileSync(file, 'utf8').trim() || null;
  } catch {
    return null;
  }
}

function send(res, status, body, type = 'application/json') {
  res.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' });
  res.end(type === 'application/json' ? JSON.stringify(body) : body);
}

/**
 * Builds the HTTP server. Options exist so the tests can point it at a
 * temporary build stamp and a fake environment.
 */
function createServer({
  env = process.env.NODE_ENV || 'development',
  stampFile = path.join(ROOT, 'dist', 'asset-version.txt'),
} = {}) {
  const startedAt = Date.now();

  return http.createServer((req, res) => {
    const { pathname } = new URL(req.url, 'http://localhost');

    if (req.method !== 'GET') {
      return send(res, 405, { error: 'Method not allowed' });
    }

    if (pathname === '/') {
      return send(res, 200, { message: 'Hello from shared hosting', environment: env });
    }

    if (pathname === '/health') {
      // The commit the pipeline deployed. CI writes it into dist/asset-version.txt.
      const assetVersion = readBuildStamp(stampFile);
      const checks = { buildStamp: assetVersion ? 'ok' : 'error' };
      // Without a stamp we cannot prove which code is running, so say so
      // with a 503 and a JSON body instead of pretending to be healthy.
      const healthy = Object.values(checks).every((value) => value === 'ok');
      return send(res, healthy ? 200 : 503, {
        status: healthy ? 'healthy' : 'unhealthy',
        uptime: (Date.now() - startedAt) / 1000,
        environment: env,
        build: { assetVersion },
        checks,
      });
    }

    // The pipeline reads this over HTTP to prove the new files are the ones being served.
    if (pathname === '/dist/asset-version.txt') {
      const assetVersion = readBuildStamp(stampFile);
      return assetVersion
        ? send(res, 200, assetVersion, 'text/plain')
        : send(res, 404, { error: 'No build stamp' });
    }

    // A deliberate 400, so the smoke test can assert on an error status too.
    if (pathname === '/demo/400') {
      return send(res, 400, { error: 'This route always answers 400, on purpose' });
    }

    return send(res, 404, { error: 'Not found' });
  });
}

module.exports = { createServer };
