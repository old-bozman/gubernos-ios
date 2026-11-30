#!/usr/bin/env node
// App Store Connect API from the Mac, with the team key (no dependencies). The key stays outside the repo:
// ~/.config/gubernos/asc.json {keyId, issuerId, keyPath} and the .p8 in ~/.appstoreconnect/private_keys/.
//   node scripts/asc.mjs app                      the app record (id, name, bundle id)
//   node scripts/asc.mjs builds                   the latest builds and their processing state
//   node scripts/asc.mjs groups                   TestFlight groups (internal / external, testers)
//   node scripts/asc.mjs GET /v1/...              any read; POST / PATCH take a JSON body as the next argument
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const BUNDLE = 'app.gubernos';
const cfgFile = path.join(os.homedir(), '.config', 'gubernos', 'asc.json');
const cfg = JSON.parse(fs.readFileSync(cfgFile, 'utf8'));
const key = fs.readFileSync(cfg.keyPath.replace(/^~/, os.homedir()), 'utf8');

const b64 = (x) => Buffer.from(typeof x === 'string' ? x : JSON.stringify(x)).toString('base64url');
function token() {
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'ES256', kid: cfg.keyId, typ: 'JWT' }), body = b64({ iss: cfg.issuerId, iat: now, exp: now + 15 * 60, aud: 'appstoreconnect-v1' });
  const sig = crypto.sign('sha256', Buffer.from(`${head}.${body}`), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  return `${head}.${body}.${sig}`;
}
export async function asc(method, url, body) {
  const r = await fetch(`https://api.appstoreconnect.apple.com${url}`, {
    method, headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' }, body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text(), j = text ? JSON.parse(text) : {};
  if (!r.ok) throw new Error(`${method} ${url} → ${r.status} ${(j.errors || []).map((e) => `${e.title}: ${e.detail}${e.meta?.associatedErrors ? ` ${JSON.stringify(e.meta.associatedErrors)}` : ''}`).join('; ')}`);
  return j;
}
export const appId = async () => (await asc('GET', `/v1/apps?filter[bundleId]=${BUNDLE}`)).data[0]?.id;

// the commands above, when run as a script (scripts that import asc / appId get no output)
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await cli();
async function cli() {
  const [cmd = 'app', ...rest] = process.argv.slice(2);
  if (cmd === 'app') {
    const a = (await asc('GET', `/v1/apps?filter[bundleId]=${BUNDLE}`)).data[0];
    console.log(a ? `${a.id} · ${a.attributes.name} · ${a.attributes.bundleId} · ${a.attributes.primaryLocale}` : `no app with bundle id ${BUNDLE}`);
  } else if (cmd === 'builds') {
    const b = await asc('GET', `/v1/builds?filter[app]=${await appId()}&sort=-uploadedDate&limit=5&fields[builds]=version,uploadedDate,processingState,expired`);
    for (const x of b.data) console.log(`${x.attributes.version} · ${x.attributes.uploadedDate.slice(0, 16)} · ${x.attributes.processingState}${x.attributes.expired ? ' · expired' : ''} · ${x.id}`);
  } else if (cmd === 'groups') {
    const g = await asc('GET', `/v1/apps/${await appId()}/betaGroups?fields[betaGroups]=name,isInternalGroup,hasAccessToAllBuilds,publicLinkEnabled`);
    for (const x of g.data) {
      const t = await asc('GET', `/v1/betaGroups/${x.id}/betaTesters?limit=200&fields[betaTesters]=email`);
      console.log(`${x.attributes.name} · ${x.attributes.isInternalGroup ? 'internal' : 'external'}${x.attributes.hasAccessToAllBuilds ? ' · all builds' : ''} · ${t.data.length} testers · ${x.id}`);
    }
  } else if (/^(GET|POST|PATCH|DELETE)$/.test(cmd)) {
    console.log(JSON.stringify(await asc(cmd, rest[0], rest[1] ? JSON.parse(rest[1]) : undefined), null, 2));
  } else {
    console.error('usage: node scripts/asc.mjs app | builds | groups | GET /v1/…'); process.exit(1);
  }
}
