// firebase emulators:exec --project demo-trainy-qa --only auth,storage "node tool/test_storage_rules.mjs"
import assert from 'node:assert/strict';

const project = 'demo-trainy-qa';
assert.equal(process.env.GCLOUD_PROJECT, project, 'Run via emulators:exec with demo-trainy-qa');

function localOrigin(variable) {
  const match = /^(?:127\.0\.0\.1|localhost):([1-9]\d{0,4})$/.exec(process.env[variable]);
  assert(match && Number(match[1]) <= 65535, `Missing or non-local ${variable}`);
  return `http://127.0.0.1:${match[1]}`;
}

const auth = localOrigin('FIREBASE_AUTH_EMULATOR_HOST');
const storage = localOrigin('FIREBASE_STORAGE_EMULATOR_HOST');
const bucket = `${storage}/v0/b/${project}.firebasestorage.app/o`;
const payload = 'test archive contents';
let checks = 0;

async function request(url, expected, options = {}) {
  const response = await fetch(url, {
    ...options,
    redirect: 'error',
    signal: AbortSignal.timeout(10000),
  });
  assert.equal(response.status, expected, `${options.method ?? 'GET'} ${url} returned ${response.status}, expected ${expected}`);
  checks++;
  return response.text();
}

async function account() {
  const response = await request(`${auth}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo`, 200, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ returnSecureToken: true }),
  });
  const { localId, idToken } = JSON.parse(response);
  assert(localId && idToken);
  return { root: `users/${localId}`, headers: { Authorization: `Firebase ${idToken}` } };
}

function upload(user, name, expected = 200, contentType = 'application/zip') {
  return request(`${bucket}?name=${encodeURIComponent(name)}`, expected, {
    method: 'POST',
    headers: {
      ...user.headers,
      'X-Goog-Upload-Protocol': 'multipart',
      'Content-Type': 'multipart/related; boundary=trainy',
    },
    body: [
      '--trainy', 'Content-Type: application/json', '', JSON.stringify({ name, contentType }),
      '--trainy', `Content-Type: ${contentType}`, '', payload, '--trainy--', '',
    ].join('\r\n'),
  });
}

function object(user, name, expected, method = 'GET', query = '') {
  return request(`${bucket}/${encodeURIComponent(name)}${query}`, expected, { method, headers: user?.headers });
}

async function list(user, folder, expected = 200) {
  const params = new URLSearchParams({ prefix: folder + '/', delimiter: '/', maxResults: '100' });
  const body = await request(`${bucket}?${params}`, expected, { headers: user.headers });
  if (expected === 200) return JSON.parse(body);
}

const owner = await account();
const other = await account();
const root = owner.root;
const v2 = root + '/backups/v2';
const latest = v2 + '/latest.zip';
const snapshot = v2 + '/1800000000000.zip';
const legacy = root + '/backup/latest.json';
const unrelated = other.root + '/backups/v2/latest.zip';

await object(owner, latest, 404);
await upload(other, unrelated);
await upload(owner, snapshot);
await upload(owner, latest);
await upload(owner, latest); // Update the alias on subsequent backups.
assert.equal(JSON.parse(await object(owner, latest, 200)).contentType, 'application/zip');
assert.equal(await object(owner, latest, 200, 'GET', '?alt=media'), payload);
// The old JSON namespace is retired, even for its former owner.
await upload(owner, legacy, 403, 'application/json');
await object(owner, legacy, 403);
await object(owner, legacy, 403, 'DELETE');
await list(owner, root + '/backup', 403);

await upload(owner, latest, 403, 'text/plain');
await upload(owner, v2 + '/invalid.zip', 403);
await upload(owner, root + '/private/latest.zip', 403);
await list(owner, root + '/private', 403);
await object(null, latest, 403);
await object(other, legacy, 403);
await object(other, latest, 403);
await object(other, latest, 403, 'DELETE');
await upload(other, latest, 403);
await list(other, root, 403);

// The app walks the owner's folders before it verifies deletion.
assert.deepEqual((await list(owner, root)).prefixes, [root + '/backups/']);
assert.deepEqual((await list(owner, root + '/backups')).prefixes, [v2 + '/']);
assert.deepEqual((await list(owner, v2)).items.map(item => item.name).sort(), [snapshot, latest]);
await object(owner, snapshot, 204, 'DELETE');
await object(owner, latest, 204, 'DELETE');
const remaining = await list(owner, root);
assert(!remaining.items?.length && !remaining.prefixes?.length && !remaining.nextPageToken);
await object(owner, latest, 404);
await object(other, unrelated, 200);
console.log(`Firebase emulator checks passed (${checks} requests).`);
