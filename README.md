# Node on shared hosting, deployed with GitHub Actions

A tiny Node server and a push-to-deploy pipeline for **cPanel shared hosting** (the Node.js app feature that runs on Passenger). Push to `main`, and a few minutes later the new code is live. If it isn't live, the pipeline goes red and tells you why.

The point is the pipeline, so the app is deliberately boring: a plain `http` server with no framework. It answers `200` on `/`, a JSON `/health`, a deliberate `400` on `/demo/400`, and `404` for everything else.

This repo goes with a blog post about why "the workflow went green" and "the site is up" are two different things. Fork it, swap in your own app, keep the pipeline.

## What happens when you push to `main`

1. **Test.** `npm ci` and `npm test`. A failing test stops everything.
2. **Stamp.** The commit SHA is written to `dist/asset-version.txt`. This is how the pipeline later proves the server runs *this* commit. `dist/` is not committed (it is in `.gitignore`); CI creates it on the runner, and the FTP step uploads whatever is in the working folder.
3. **Validate secrets.** A missing secret fails immediately, by name, before anything is uploaded.
4. **Work out the paths.** One secret, two views of the same folder (see below).
5. **Upload over FTPS.** Only changed files go up. `node_modules` and `.env` never do.
6. **SSH in.** Run `npm ci --omit=dev` using the app's own Node (and only if `package-lock.json` changed), then touch `tmp/restart.txt` so Passenger restarts the app.
7. **Health check.** Poll `/health` until it returns JSON, then sample twice to make sure uptime is climbing (a crash loop answers once and dies). Check it reports the right commit and environment. It waits out a slow cold boot, up to 3 minutes.
8. **Retry once.** If the health check fails, print the app's `stderr.log`, restart Passenger again, and look again before giving up. Passenger sometimes fails to spawn the app and keeps serving an error page until it is restarted a second time.
9. **Artifact check.** `/dist/asset-version.txt`, fetched over HTTP, must equal the commit just deployed.
10. **Smoke test.** `/` is 200, `/health` is 200, `/demo/400` is 400, a missing route is 404.

```
.github/workflows/ci.yml       tests on pull requests and on every branch except main
.github/workflows/deploy.yml   the pipeline above
scripts/verify-remote-health.sh      step 7 and 8
scripts/verify-remote-artifacts.sh   step 9
scripts/verify-remote-smoke.sh       step 10
src/server.js, app.js          the app (app.js is what cPanel starts)
test/server.test.js            tests, using Node's built-in runner
```

## Walkthrough

### 1. Try the app locally

```bash
npm install
npm test
NODE_ENV=production PORT=3000 node app.js   # in another terminal: curl -i localhost:3000/health
```

`/health` answers `503` locally in production mode until `dist/asset-version.txt` exists. That is intentional: without a build stamp the app cannot say which code it is running. `mkdir -p dist && echo local > dist/asset-version.txt` makes it healthy.

### 2. Create the app in cPanel

In cPanel open **Setup Node.js App** (the menu name varies slightly between hosts) and **Create Application**:

| Field | Value |
|---|---|
| Node.js version | 20 or newer |
| Application mode | **Production** (this sets `NODE_ENV=production`, which the health check expects) |
| Application root | the folder name, e.g. `myapp` |
| Application URL | the domain or subdomain that should serve it |
| Application startup file | `app.js` |

Make sure the domain's document root points at the same place the app serves from. A mismatch makes the web server answer with its own error page and the request never reaches your app, whatever your code does.

### 3. Give GitHub a way in

You need SSH and FTP access to the same account.

- **SSH key.** In cPanel, **SSH Access**, then **Manage SSH Keys**. Generate a key, **Authorize** it, and keep the private half.
- **FTP.** The pipeline logs in with your cPanel account's FTP credentials. Use the hostname shown on cPanel's **FTP Accounts** page.

### 4. Add the secrets

Repository, **Settings**, **Secrets and variables**, **Actions**. Or from a terminal (`gh` prompts for the value, so it never lands in your shell history):

```bash
gh secret set CPANEL_FTP_HOST
gh secret set CPANEL_FTP_USER
gh secret set CPANEL_FTP_PASSWORD
gh secret set CPANEL_SSH_KEY < path/to/private_key
gh secret set DEPLOY_PATH
gh secret set SITE_URL
```

| Secret | Example | Notes |
|---|---|---|
| `CPANEL_FTP_HOST` | `ftp.example.com` | Also used as the SSH host |
| `CPANEL_FTP_USER` | `youraccount` | Also used as the SSH user |
| `CPANEL_FTP_PASSWORD` | | |
| `CPANEL_SSH_KEY` | contents of the private key | The whole file, including the `BEGIN` and `END` lines |
| `DEPLOY_PATH` | `/home/youraccount/myapp` | The **absolute** path. The last folder name must equal the Application root in cPanel |
| `SITE_URL` | `https://example.com` | No trailing slash needed |

**Why one path works for both FTP and SSH.** Over SSH the app is at `/home/youraccount/myapp`. Over FTP, cPanel logs you in *at* `/home/youraccount`, so the same folder is just `/myapp/`. The workflow derives the FTP path by stripping `/home/<user>` from `DEPLOY_PATH`.

**Why the last folder name matters.** cPanel keeps the app's Node environment at `~/nodevenv/<application root>/<version>/`. The SSH step finds it from the folder name, and activates it before `npm ci`. The shell you get over SSH has *a* Node on the path, but not necessarily the one Passenger runs your app with, and native modules built for the wrong version crash on boot.

### 5. First deploy

Merge or push to `main`, or run **Deploy** by hand from the Actions tab. Watch the steps. (A fresh fork's first run stops at **Validate required secrets** and names whatever is missing. That is expected, and nothing has been uploaded at that point.) The first run uploads everything and runs `npm ci`; later runs skip it unless the lockfile changed.

### 6. The everyday flow

Work on a branch and open a pull request: `ci.yml` runs the tests. Merge to `main`: `deploy.yml` tests again, then deploys. A second environment is the same workflow on another branch with its own secrets: copy `deploy.yml`, change the branch, and point the secrets at a staging folder and URL.

## When it goes red

The error messages are written to say what happened. The usual ones:

| You see | It means |
|---|---|
| `Missing secret: X` | Add it under Settings, Secrets. Nothing was uploaded. |
| `No cPanel Node environment found` | The last folder in `DEPLOY_PATH` isn't the Application root name in cPanel. |
| Health attempts like `HTTP 503: ... temporarily busy` that eventually pass | A slow cold boot. The check allows up to 3 minutes, then retries once after a second restart. |
| Health never gets JSON, even after the second restart | Read the `stderr.log` tail the pipeline printed. Common causes: missing `node_modules`, the app crashing on boot, the app paused in cPanel, or a domain/Application URL mismatch. |
| `Running the wrong build. Expected abc but the app reports xyz` | The upload landed but the app didn't restart, or the files didn't land. |
| `The server is serving build X, but this deploy is Y` | Same, caught by the artifact check. |
| `GET /demo/400 returned 200, expected 400` | The smoke test is doing its job. Update it when you change your routes. |

## Make it yours

- Replace `src/` and `test/` with your app. Keep `app.js` as the entry point, and keep a `/health` that returns JSON and reports `build.assetVersion` and `uptime`.
- If you have a build step (CSS, a bundler), run it before the stamp step in `deploy.yml`. Anything it writes to `dist/` is uploaded.
- Edit the smoke test to list your real routes and the status codes they should return.

## Notes

- The tests run in CI. The scripts were exercised against a local copy of this server (passing, wrong commit, and nothing listening). The cPanel steps follow the pattern I use to deploy my own sites, but hosts differ, so expect to adjust the cPanel details.
- This is the Passenger / Node.js Selector setup common on cPanel hosts. It isn't a general guide to every shared host.

## License

MIT
