import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const workflow = fs.readFileSync(path.join(process.cwd(), '.github/workflows/windows-app-regression.yml'), 'utf8');

test('cross-repository Windows app workflow supports manual and reusable execution', () => {
  assert.match(workflow, /workflow_dispatch:/);
  assert.match(workflow, /workflow_call:/);
  assert.match(workflow, /runs-on: \[self-hosted, windows, x64, sandbox\]/);
  assert.match(workflow, /scripts\/Start-WindowsApp\.ps1/);
  assert.match(workflow, /WaitForResult = \$true/);
});

test('Windows app workflow constrains source paths and keeps guest networking disabled by default', () => {
  assert.match(workflow, /StartsWith\(\$prefix, \[StringComparison\]::OrdinalIgnoreCase\)/);
  assert.match(workflow, /enable_networking:[\s\S]*default: false/);
  assert.match(workflow, /ENABLE_NETWORKING/);
  assert.match(workflow, /source_repo_token/);
  assert.match(workflow, /actions\/upload-artifact@v4/);
});
