import { test, expect } from '@playwright/test';
import { enableAds, stubAdSense } from '../../../helpers/ads';

test.describe('Books ads, signed-in non-member', () => {
  test('a signed-in non-member gets ads on the homepage', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await expect.poll(() => requests.length, { timeout: 15_000 }).toBe(1);
    expect(requests[0]).toContain('client=ca-pub-2193700692946691');
  });
});
