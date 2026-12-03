import { test, expect } from '@playwright/test';

test('site responds and renders a document', async ({ page }) => {
  const pageErrors: string[] = [];
  page.on('pageerror', error => pageErrors.push(error.message));

  const response = await page.goto('/');
  expect(response, 'navigation should return an HTTP response').not.toBeNull();
  expect(response!.status(), 'site should respond successfully').toBeLessThan(400);
  await expect(page.locator('body')).toBeVisible();
  await expect(page.locator('body')).not.toBeEmpty();
  expect(pageErrors, 'page should not emit uncaught JavaScript errors').toEqual([]);
});
