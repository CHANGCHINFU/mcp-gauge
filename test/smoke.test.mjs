import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';

test('package metadata and built artifact exist', () => {
  const pkg = JSON.parse(readFileSync('package.json', 'utf8'));
  assert.equal(pkg.name, 'mcp-gauge-x402');
  assert.ok(existsSync('dist/index.js'), 'dist/index.js must be built');
  assert.ok(existsSync('SECURITY.md'), 'SECURITY.md must exist');
  assert.ok(existsSync('examples/contracts/TruthBearSafeGuard.sol'), 'Safe Guard example must exist');
});

test('public repo contains zero private server secrets or vault binaries', () => {
  assert.ok(!existsSync('.env'), '.env must never be committed');
  assert.ok(!existsSync('y_vault_128slot_v1.bin'), 'vault binary must never be in public repo');
  const sec = readFileSync('SECURITY.md', 'utf8');
  assert.ok(sec.includes('0xb1C12F794b76A1135963D749459db7c2E06878e1'), 'Escrow V2.2 address present');
});
