import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createDecipheriv, randomBytes } from 'node:crypto';
import { encryptBearerToken, envModuleSource } from '../scripts/auth-token.mjs';

const key = randomBytes(32);
// APIサーバー側と同じ手順（IV 12バイト || 暗号文 || タグ 16バイト）で復号します。
function decrypt(value) {
  assert.match(value, /^[\w-]+$/);
  const data = Buffer.from(value, 'base64url');
  const decipher = createDecipheriv('aes-256-gcm', key, data.subarray(0, 12));
  decipher.setAuthTag(data.subarray(-16));
  return Buffer.concat([decipher.update(data.subarray(12, -16)), decipher.final()]).toString('utf8');
}

test('ベアラートークンをAES-256-GCMで暗号化し、APIサーバーと同じ鍵で復号できる', () => {
  const token = 'secret-トークン/+=';
  const first = encryptBearerToken(token, key.toString('base64'));
  assert.equal(decrypt(first), token);
  assert.notEqual(encryptBearerToken(token, key.toString('base64')), first);
  const source = envModuleSource({ API_BEARER_TOKEN: ` ${token}\n`, API_TOKEN_ENCRYPTION_KEY: key.toString('base64') });
  assert.equal(decrypt(source.match(/^export const encryptedBearerToken = "([\w-]+)";\n$/)[1]), token);
  assert.ok(!source.includes(token) && !source.includes(key.toString('base64')));
});
test('トークン・鍵の未設定と、256ビット以外の鍵を拒否', () => {
  assert.throws(() => envModuleSource({ API_TOKEN_ENCRYPTION_KEY: key.toString('base64') }), /API_BEARER_TOKEN/);
  assert.throws(() => envModuleSource({ API_BEARER_TOKEN: 'token' }), /API_TOKEN_ENCRYPTION_KEY/);
  assert.throws(() => encryptBearerToken('token', randomBytes(16).toString('base64')), /32バイト/);
});
