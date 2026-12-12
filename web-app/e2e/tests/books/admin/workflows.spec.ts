import { test, expect } from '@playwright/test';

test.describe('Books Admin Workflows', () => {
  test('sidebar reaches Workflows, the summary and table render, and a run opens', async ({ page }) => {
    await page.goto('/admin');
    await page.getByTestId('admin-sidebar').getByRole('link', { name: 'Workflows', exact: true }).click();

    await expect(page).toHaveURL(/\/admin\/workflows/);
    await expect(page.getByRole('heading', { name: 'Workflows', exact: true })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Runs by workflow' })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Running now' })).toBeVisible();
    await expect(page.getByRole('heading', { name: /^Needs attention/ })).toBeVisible();
    await expect(page.getByTestId('workflow-filters')).toBeVisible();

    const rows = page.getByTestId('run-row');
    if ((await rows.count()) === 0) {
      await expect(page.getByTestId('no-runs')).toBeVisible();
      return;
    }

    await rows.first().getByRole('link', { name: /^#\d+$/ }).click();
    await expect(page).toHaveURL(/\/admin\/workflows\/\d+/);
    await expect(page.getByRole('heading', { name: /^Workflow run #\d+$/ })).toBeVisible();
    await expect(page.getByTestId('run-header')).toBeVisible();
    await expect(page.getByTestId('workflow-run')).toBeVisible();
  });
});
