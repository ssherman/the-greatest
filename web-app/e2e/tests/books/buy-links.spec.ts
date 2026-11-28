import { test, expect } from '@playwright/test';

const AMAZON_HREF = /^https:\/\/www\.amazon\.com\/dp\/[A-Z0-9]+\?tag=[^&]+/;
const DISCLOSURE = 'As an Amazon Associate we earn from qualifying purchases.';

test.describe('Buy links', () => {
  test('the book page shows a buy box with sponsored store links', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const box = page.getByTestId('buy-links-box');
    await expect(box).toBeVisible();

    const amazon = box.locator('a[href*="amazon.com"]').first();
    await expect(amazon).toHaveAttribute('href', AMAZON_HREF);
    await expect(amazon).toHaveAttribute('rel', /sponsored/);
    await expect(amazon).toHaveAttribute('target', '_blank');
  });

  test('a homepage card carries a buy line with an Amazon link', async ({ page }) => {
    await page.goto('/');

    const line = page.getByTestId('buy-links-card-line').first();
    await expect(line).toBeVisible();

    const amazon = line.locator('a[href*="amazon.com"]').first();
    await expect(amazon).toHaveAttribute('href', AMAZON_HREF);
    await expect(amazon).toHaveAttribute('rel', /sponsored/);
  });

  test('the footer carries the affiliate disclosure', async ({ page }) => {
    await page.goto('/');

    await expect(page.getByRole('contentinfo')).toContainText(DISCLOSURE);
  });
});
