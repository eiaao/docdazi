#!/usr/bin/env node
// Writes latest.json, which tells an installed DocDazi where its update is.
// Usage: update-manifest.mjs <folder with the signed installers> <version>
//
// Each signature is first checked with the public key the app carries: a release signed with
// another key could never be installed by anyone.

import { createHash, createPublicKey, verify } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const text = (base64) => Buffer.from(base64, 'base64').toString();
const bytes = (base64) => Buffer.from(base64, 'base64');

/** Throws unless `signature` (a .sig file, minisign) was made by `pubkey` for this file and version. */
export function check(file, signature, pubkey, version) {
  const [, signed, comment, sealed] = text(signature).split('\n').map((line) => line.trim());
  const key = bytes(text(pubkey).split('\n')[1]);
  const mark = bytes(signed);
  if (mark.subarray(0, 2).toString() !== 'ED' || !mark.subarray(2, 10).equals(key.subarray(2, 10))) throw new Error('Signed with another key');
  const publicKey = createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: key.subarray(10).toString('base64url') }, format: 'jwk' });
  if (!verify(null, createHash('blake2b512').update(file).digest(), publicKey, mark.subarray(10))) throw new Error('The file is not the one signed');
  const trusted = comment.replace('trusted comment: ', '');
  if (!verify(null, Buffer.concat([mark.subarray(10), Buffer.from(trusted)]), publicKey, bytes(sealed))) throw new Error('The signed comment was changed');
  if (!trusted.split('\t').includes(`version:${version}`)) throw new Error(`Not signed for version ${version}: ${trusted}`);
}

if (import.meta.filename === process.argv[1]) {
  const [, , folder, version] = process.argv;
  const { plugins } = JSON.parse(readFileSync(join(import.meta.dirname, '../src-tauri/tauri.conf.json'), 'utf8'));
  const platforms = {};
  for (const [platform, name] of [['windows-x86_64', `DocDazi-${version}-windows-x64-setup.exe`], ['linux-x86_64', `DocDazi-${version}-linux-x64.AppImage`]]) {
    const signature = readFileSync(join(folder, `${name}.sig`), 'utf8').trim();
    check(readFileSync(join(folder, name)), signature, plugins.updater.pubkey, version);
    platforms[platform] = { signature, url: `https://github.com/eiaao/docdazi/releases/download/v${version}/${name}` };
  }
  writeFileSync(join(folder, 'latest.json'), `${JSON.stringify({ version, platforms }, null, 2)}\n`);
}
