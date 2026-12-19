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

  test('the 2025 page shows book cards and opens a list it was built from', async ({ page }) => {
    await page.goto('/rankings/years');
    const link = page.getByRole('link', { name: 'The Best Books of 2025' }).first();
    test.skip((await link.count()) === 0, 'no public 2025 ranking in this database');
    await expect(link).toHaveAttribute('href', '/rankings/years/2025');

    await link.click();

    await expect(page.getByRole('heading', { name: 'The Best Books of 2025', level: 1 })).toBeVisible();
    await expect(page.locator('.card h2 a').first()).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Built from these lists' })).toBeVisible();

    const firstList = page.locator('main a[href^="/lists/"]').first();
    await firstList.click();
    await expect(page).toHaveURL(/\/lists\/\d+$/);
  });

  test('a book on a 2025 year ranking shows the year-end group', async ({ page }) => {
    const response = await page.goto('/rankings/years/2025');
    test.skip(response?.status() === 404, 'no public 2025 ranking in this database');

    await page.locator('.card h2 a').first().click();

    await expect(page).toHaveURL(/\/book\//);
    const group = page.getByTestId('book-year-lists');
    await expect(group).toBeVisible();
    await expect(group.getByRole('heading', { name: 'Year-end lists', exact: true })).toBeVisible();
  });
});

test.describe('Year-end lists entry points', () => {
  test('the Year-end lists tab on /lists opens the year rankings', async ({ page }) => {
    await page.goto('/lists');
    await page.getByRole('link', { name: 'Year-end lists' }).click();

    await expect(page).toHaveURL(/\/rankings\/years$/);
    await expect(page.getByRole('heading', { name: 'Best books by year', level: 1 })).toBeVisible();
  });

  test('the old /lists/year-end address redirects to the year rankings', async ({ page }) => {
    await page.goto('/lists/year-end');

    await expect(page).toHaveURL(/\/rankings\/years$/);
  });

  test('a "N lists" link opens that year\'s lists', async ({ page }) => {
    await page.goto('/rankings/years');
    const listLinks = page.locator('main a[href^="/rankings/years/"][href$="/lists"]');
    test.skip((await listLinks.count()) === 0, 'no public year rankings in this database');

    await listLinks.first().click();

    await expect(page).toHaveURL(/\/rankings\/years\/\d{4}\/lists$/);
    await expect(page.locator('main a[href^="/lists/"]').first()).toBeVisible();
  });
});
