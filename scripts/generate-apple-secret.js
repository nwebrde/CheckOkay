#!/usr/bin/env node

const fs = require('fs');
const crypto = require('crypto');
const path = require('path');

const KEY_ID    = '5X9XQ47X7W';
const TEAM_ID   = 'LZH6XCD46X';
const CLIENT_ID = 'de.nweber.checkokay.web';

// Update this path if your .p8 file lives elsewhere
const KEY_PATH  = process.argv[2] || path.join(__dirname, '../apps/next/server/lib/AuthKey_5X9XQ47X7W.p8');

if (!fs.existsSync(KEY_PATH)) {
  console.error(`Error: key file not found at: ${KEY_PATH}`);
  console.error('Usage: node scripts/generate-apple-secret.js [/path/to/AuthKey_DLFA4AWH5W.p8]');
  process.exit(1);
}

const privateKey = fs.readFileSync(KEY_PATH, 'utf8');

const header  = Buffer.from(JSON.stringify({ alg: 'ES256', kid: KEY_ID })).toString('base64url');
const now     = Math.floor(Date.now() / 1000);
const payload = Buffer.from(JSON.stringify({
  iss: TEAM_ID,
  iat: now,
  exp: now + 15552000, // 180 days
  aud: 'https://appleid.apple.com',
  sub: CLIENT_ID,
})).toString('base64url');

const sign = crypto.createSign('SHA256');
sign.update(header + '.' + payload);
const signature = sign.sign({ key: privateKey, dsaEncoding: 'ieee-p1363' }).toString('base64url');

const secret = `${header}.${payload}.${signature}`;

console.log('\nNew APPLE_CLIENT_SECRET:\n');
console.log(secret);
console.log('\nValid for 180 days from today.');
console.log('Update this value in your .env / hosting environment.');
