import { test, expect } from '@playwright/test';
import { seed } from '../../../support/seed';

// The books-account E2E user is never a member and owns one seeded ranking
// ("E2E read-only ranking", Services::E2e::Prepare). A non-member sees it
// read-only: a members prompt and a details form, no tuning controls.
// Prepare resets it to shared on every run; the details test puts it back
// itself so reruns inside one prepare pass too. Never delete it here.

test.describe('A non-member owner of a ranking', () => {
  test('sees the manage page read-only', async ({ page }) => {
    await page.goto(`/my/rankings/${seed().read_only_ranking_id}`);

    const prompt = page.getByTestId('members-prompt');
    await expect(prompt).toBeVisible();
    await expect(prompt.getByRole('link', { name: 'Become a member' })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Edit', exact: true })).toHaveCount(0);
    await expect(page.getByRole('link', { name: 'Manage lists' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Refresh weights and rankings' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Delete' })).toBeVisible();
  });

  test('can un-share and re-share it through the details form', async ({ page }) => {
    const id = seed().read_only_ranking_id;
    await page.goto(`/my/rankings/${id}`);
    const prompt = page.getByTestId('members-prompt');

    await prompt.getByLabel('Share via link').uncheck();
    await prompt.getByRole('button', { name: 'Save details' }).click();
    await expect(page).toHaveURL(new RegExp(`/my/rankings/${id}$`));
    await expect(page.locator('.badge', { hasText: 'Private' })).toBeVisible();

    await prompt.getByLabel('Share via link').check();
    await prompt.getByRole('button', { name: 'Save details' }).click();
    await expect(page.locator('.badge', { hasText: 'Shared' })).toBeVisible();
  });

  test('is sent back from the lists page with the members message', async ({ page }) => {
    const id = seed().read_only_ranking_id;
    await page.goto(`/my/rankings/${id}/lists`);

    await expect(page).toHaveURL(new RegExp(`/my/rankings/${id}$`));
    await expect(page.getByText('Become a member to keep tuning this ranking.').first()).toBeVisible();
  });
});
