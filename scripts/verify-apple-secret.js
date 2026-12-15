#!/usr/bin/env node
// Decodes and prints the Apple client secret JWT claims (no verification, just inspection)

const secret = process.argv[2];

if (!secret) {
  console.error('Usage: node scripts/verify-apple-secret.js <APPLE_CLIENT_SECRET>');
  process.exit(1);
}

const parts = secret.split('.');
if (parts.length !== 3) {
  console.error('Error: not a valid JWT (expected 3 parts separated by dots)');
  process.exit(1);
}

const header  = JSON.parse(Buffer.from(parts[0], 'base64url').toString());
const payload = JSON.parse(Buffer.from(parts[1], 'base64url').toString());

const now     = Math.floor(Date.now() / 1000);
const expDate = new Date(payload.exp * 1000).toISOString();
const iatDate = new Date(payload.iat * 1000).toISOString();
const daysLeft = Math.floor((payload.exp - now) / 86400);

console.log('\nHeader:');
console.log(JSON.stringify(header, null, 2));
console.log('\nPayload:');
console.log(JSON.stringify(payload, null, 2));
console.log('\n--- Validation ---');
console.log(`iss (team id):    ${payload.iss}`);
console.log(`sub (client id):  ${payload.sub}`);
console.log(`aud:              ${payload.aud}`);
console.log(`kid (key id):     ${header.kid}`);
console.log(`iat:              ${iatDate}`);
console.log(`exp:              ${expDate}  (${daysLeft} days remaining)`);

const EXPECTED = {
  iss: 'LZH6XCD46X',
  sub: 'de.nweber.checkokay.web',
  aud: 'https://appleid.apple.com',
  kid: '5X9XQ47X7W',
};

let ok = true;
for (const [k, v] of Object.entries(EXPECTED)) {
  const actual = k === 'kid' ? header.kid : payload[k];
  if (actual !== v) {
    console.log(`MISMATCH ${k}: expected "${v}", got "${actual}"`);
    ok = false;
  }
}
if (payload.exp < now) { console.log('EXPIRED'); ok = false; }
if (payload.iat > now + 60) { console.log('WARNING: iat is in the future (clock skew?)'); ok = false; }

console.log(ok ? '\nAll checks passed.' : '\nOne or more checks failed.');
