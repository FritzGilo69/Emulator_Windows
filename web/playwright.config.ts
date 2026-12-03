import { defineConfig, devices } from '@playwright/test';
import path from 'node:path';

const baseURL = process.env.WEB_BASE_URL ?? 'http://127.0.0.1:4173';
const startCommand = process.env.WEB_START_COMMAND;
const artifactsDir = path.resolve(__dirname, '..', 'artifacts');

export default defineConfig({
  testDir: './tests',
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 1 : 0,
  workers: process.env.CI ? 2 : undefined,
  reporter: [['list'], ['html', { outputFolder: path.join(artifactsDir, 'web-report'), open: 'never' }], ['json', { outputFile: path.join(artifactsDir, 'web-results.json') }]],
  outputDir: path.join(artifactsDir, 'web-test-results'),
  use: {
    baseURL,
    screenshot: 'only-on-failure',
    video: 'retain-on-failure',
    trace: 'retain-on-failure',
    actionTimeout: 10_000,
    navigationTimeout: 30_000,
  },
  projects: [
    { name: 'chromium', use: { ...devices['Desktop Chrome'] } },
    { name: 'firefox', use: { ...devices['Desktop Firefox'] } },
    { name: 'webkit', use: { ...devices['Desktop Safari'] } },
  ],
  ...(startCommand ? {
    webServer: {
      command: startCommand,
      cwd: '..',
      url: baseURL,
      reuseExistingServer: !process.env.CI,
      timeout: 120_000,
      stdout: 'pipe' as const,
      stderr: 'pipe' as const,
    },
  } : {}),
});
