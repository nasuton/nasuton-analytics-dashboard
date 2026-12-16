import { createCipheriv, randomBytes } from 'node:crypto';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const envFile = fileURLToPath(new URL('../.env', import.meta.url));

// 既に設定済みの環境変数（CIのSecretsなど）は.envで上書きしません。
export function loadEnv(file = envFile) {
  if (existsSync(file)) process.loadEnvFile(file);
}

// AES-256-GCM。出力は base64url( IV 12バイト || 暗号文 || 認証タグ 16バイト )。
export function encryptBearerToken(token, base64Key) {
  if (!token) throw new Error('API_BEARER_TOKEN が設定されていません。');
  if (!base64Key) throw new Error('API_TOKEN_ENCRYPTION_KEY が設定されていません。');
  const key = Buffer.from(base64Key, 'base64');
  if (key.length !== 32) throw new Error('API_TOKEN_ENCRYPTION_KEY は32バイトの鍵をBase64で指定してください。');
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', key, iv);
  const encrypted = Buffer.concat([cipher.update(token, 'utf8'), cipher.final()]);
  return Buffer.concat([iv, encrypted, cipher.getAuthTag()]).toString('base64url');
}

// ブラウザーへ渡す js/env.js の内容。元のトークンと鍵は含めません。
export function envModuleSource(env = process.env) {
  const token = encryptBearerToken(env.API_BEARER_TOKEN?.trim(), env.API_TOKEN_ENCRYPTION_KEY?.trim());
  return `export const encryptedBearerToken = ${JSON.stringify(token)};\n`;
}
