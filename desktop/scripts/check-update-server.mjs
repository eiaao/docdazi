// Stands in for github.com and api.github.com in check-update.ps1: serves the files of one folder
// as the newest release. Usage: check-update-server.mjs <folder> <certificate.pfx> <password>
import { existsSync, readFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { basename, join } from 'node:path';

const [, , folder, pfx, passphrase] = process.argv;
createServer({ pfx: readFileSync(pfx), passphrase }, (request, response) => {
  console.log(`${request.method} ${request.headers.host}${request.url}`);
  if (request.url === '/repos/eiaao/docdazi/releases/latest') {
    const { version } = JSON.parse(readFileSync(join(folder, 'latest.json'), 'utf8'));
    response.writeHead(200, { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' });
    response.end(JSON.stringify({ tag_name: `v${version}`, html_url: 'https://github.com/eiaao/docdazi/releases' }));
    return;
  }
  const file = join(folder, basename(request.url));
  if (!request.url.startsWith('/eiaao/docdazi/releases/') || !existsSync(file)) { response.writeHead(404).end(); return; }
  const data = readFileSync(file);
  response.writeHead(200, { 'Content-Length': data.length }).end(data);
}).listen(443, () => console.log('ready'));
