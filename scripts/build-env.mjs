import { writeFile } from 'node:fs/promises';
import { loadEnv, envModuleSource } from './auth-token.mjs';

// 公開用の js/env.js を生成します。例: node scripts/build-env.mjs _site/js/env.js
const output = process.argv[2];
try {
  if (!output) throw new Error('出力先を指定してください。例: node scripts/build-env.mjs _site/js/env.js');
  loadEnv();
  await writeFile(output, envModuleSource());
  console.log(`Generated: ${output}`);
} catch (error) { console.error(error.message); process.exitCode = 1; }
