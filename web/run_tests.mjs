// `zig build web-test` entry: runs `node --test web/test/` with the Zig key names file (argv[2]) in WGZ_KEY_NAMES.
import { spawnSync } from 'node:child_process';

const r = spawnSync(process.execPath, ['--test', 'web/test/'], { stdio: 'inherit', env: { ...process.env, WGZ_KEY_NAMES: process.argv[2] } });
process.exit(r.status ?? 1);
