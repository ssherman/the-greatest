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
  test('a signed-in non-member with a stale cache gets ads after the re-check', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect.poll(() => requests.length, { timeout: 15_000 }).toBe(1);

    // Age the entry past the one-hour trust window but keep its etag, so the
    // re-check is a conditional request that answers 304. The first re-check
    // can come back 200 (the saved sign-in state carries an older etag), so
    // run one to settle the etag and then age the entry again.
    const age = () =>
      page.evaluate(() => {
        const key = 'tg:user_list_state:books';
        const entry = JSON.parse(localStorage.getItem(key)!);
        entry.checkedAt = Date.now() - 2 * 60 * 60 * 1000;
        localStorage.setItem(key, JSON.stringify(entry));
      });
    await age();
    const settle = page.waitForResponse((r) => r.url().includes('/user_list_state'));
    await page.goto('/');
    await settle;
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await age();

    requests.length = 0;
    const recheck = page.waitForResponse((r) => r.url().includes('/user_list_state'));
    await page.goto('/');
    expect((await recheck).status()).toBe(304);
    await expect.poll(() => requests.length, { timeout: 15_000 }).toBe(1);
  });
});
