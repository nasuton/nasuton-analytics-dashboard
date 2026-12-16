import http from 'node:http';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { loadEnv, envModuleSource } from './auth-token.mjs';

loadEnv();
try { envModuleSource(); }
catch (error) { console.error(`${error.message} .env を確認してください（.env.example 参照）。`); process.exit(1); }

const root = fileURLToPath(new URL('../', import.meta.url));
const port = Number(process.env.PORT ?? 4173);
const types = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml' };
const server = http.createServer(async (req, res) => {
  try {
    if (!['GET', 'HEAD'].includes(req.method)) { res.writeHead(405); res.end(); return; }
    const pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname);
    const relative = pathname === '/' ? 'index.html' : pathname.slice(1);
    if (!/^(index\.html|favicon\.svg|(css|js|vendor)\/[\w.-]+)$/.test(relative)) { res.writeHead(404); res.end('Not found'); return; }
    const filename = path.join(root, relative);
    // 暗号化済みトークンだけを配信します。元のトークンと鍵はブラウザーへ渡しません。
    const content = relative === 'js/env.js' ? Buffer.from(envModuleSource()) : await readFile(filename);
    res.writeHead(200, { 'Content-Type': `${types[path.extname(filename)] ?? 'application/octet-stream'}; charset=utf-8`, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
    res.end(req.method === 'HEAD' ? undefined : content);
  } catch (error) { res.writeHead(error.code === 'ENOENT' ? 404 : 500); res.end('Unable to load file'); }
});
server.on('error', error => { console.error(error.message); process.exitCode = 1; });
server.listen(port, '127.0.0.1', () => console.log(`Dashboard: http://127.0.0.1:${port}`));
