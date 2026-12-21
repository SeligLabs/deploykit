#!/usr/bin/env node
// node mapkit-token.mjs <key file> <team ID> <origin> [<days>]
//
// Prints a MapKit JS token: an ES256 JWT signed with an Apple key, for one
// origin, good for <days> (default 365). The key file is the JSON Parameter
// Store holds, {keyId, key}, the key being the whole .p8. The site driver's
// --mapkit-token signs one for every build this way. The token isn't secret
// (MapKit honours it only from its origin); the key file is, and nothing of
// it is printed. An app's dev server may sign its own the same way, for
// http://localhost.
import { createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { readFileSync } from 'node:fs';

function fail(message) {
  console.error(`mapkit-token: ${message}`);
  process.exit(1);
}

const [file, team, origin, daysArg = '365'] = process.argv.slice(2);
if (!file || !team || !origin) fail('usage: mapkit-token.mjs <key file> <team ID> <origin> [<days>]');
if (!/^[A-Z0-9]{10}$/.test(team)) fail(`the team ID '${team}' isn't ten letters and digits`);
// https://<host>, or http://localhost[:port] for a dev server.
if (!/^(https:\/\/[^/\s]+|http:\/\/localhost(:\d+)?)$/.test(origin)) {
  fail(`the origin '${origin}' isn't https://<host> or http://localhost[:port]`);
}
const days = Number(daysArg);
if (!Number.isInteger(days) || days < 1 || days > 365) fail('<days> takes a whole number from 1 to 365');

let stored;
try {
  stored = JSON.parse(readFileSync(file, 'utf8'));
} catch {
  fail('the key file is not JSON {keyId, key}');
}
if (typeof stored?.keyId !== 'string' || typeof stored?.key !== 'string') fail('the key file needs a keyId and a key');
const keyId = stored.keyId.trim();
if (!/^[A-Z0-9]{10}$/.test(keyId)) fail('the keyId isn\'t a ten-character Key ID');

let key;
try {
  key = createPrivateKey(stored.key);
} catch {
  fail('the key is not a readable .p8 (PKCS#8 PEM)');
}
if (key.asymmetricKeyType !== 'ec') fail('the key is not an EC (P-256) key');

const b64url = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const input = `${b64url({ alg: 'ES256', kid: keyId, typ: 'JWT' })}.${b64url({ iss: team, iat: now, exp: now + days * 86400, origin })}`;
// JWTs carry the raw r||s signature, not DER.
const signature = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' });
if (!verify('sha256', Buffer.from(input), { key: createPublicKey(key), dsaEncoding: 'ieee-p1363' }, signature)) {
  fail('the token does not verify against its own key');
}
process.stdout.write(`${input}.${signature.toString('base64url')}\n`);
