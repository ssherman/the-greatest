import { test, expect } from '@playwright/test';

test.describe('Best books by year', () => {
  test('the index loads and explains year-end lists', async ({ page }) => {
    const response = await page.goto('/rankings/years');

    expect(response?.status()).toBe(200);
    await expect(page.getByRole('heading', { name: 'Best books by year', level: 1 })).toBeVisible();
    await expect(page.getByTestId('year-lists-explainer')).toBeVisible();
  });

  test('is linked from the main ranking and from the rankings page', async ({ page }) => {
    await page.goto('/');
    await expect(page.getByRole('link', { name: 'Best books by year' })).toBeVisible();

    await page.goto('/rankings');
    await expect(page.locator('#year-end-lists')).toBeVisible();
  });

  test('a year with no lists is not found', async ({ page }) => {
    const response = await page.goto('/rankings/years/1965');

    expect(response?.status()).toBe(404);
  });

  test('a listed year opens its page', async ({ page }) => {
    await page.goto('/rankings/years');
    const yearLinks = page.locator('main a[href^="/rankings/years/"]');
    test.skip((await yearLinks.count()) === 0, 'no public year rankings in this database');

    await yearLinks.first().click();

    await expect(page).toHaveURL(/\/rankings\/years\/\d{4}$/);
    await expect(page.getByRole('heading', { level: 1 })).toContainText('The Best Books of');
  });
});
