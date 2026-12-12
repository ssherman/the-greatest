import { test, expect } from '@playwright/test';
import { enableAds, stubAdSense } from '../../../helpers/ads';

const nav = (page: any, name: string) =>
  page.locator('nav.navbar .navbar-center').getByRole('link', { name, exact: true });

test.describe('Books ads, member', () => {
  test('a member loads no ad code', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await page.locator('a[href^="/book/"]').first().click();
    await expect(page).toHaveURL(/\/book\//);
    await nav(page, 'Authors').click();
    await expect(page).toHaveURL(/\/authors/);
    await nav(page, 'Books').click();
    await nav(page, 'Authors').click();
    await page.waitForTimeout(1500);
    expect(requests).toHaveLength(0);
  });

  test('member clicks stay soft after T', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await page.evaluate(() => {
      (window as any).__marker = 1;
      sessionStorage.setItem('tg:ads:last_load', String(Date.now() - 181_000));
    });
    await nav(page, 'Authors').click();
    await expect(page).toHaveURL(/\/authors/);
    expect(await page.evaluate(() => (window as any).__marker)).toBe(1);
  });

  test('member with an empty state cache loads no ad code', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.addInitScript(() => localStorage.removeItem('tg:user_list_state:books'));
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await page.waitForTimeout(2000);
    expect(requests).toHaveLength(0);
  });

  test('members never see an ad row', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await page.waitForTimeout(2000);
    await expect(page.locator('.tg-ad-row')).toBeHidden();
  });

  // A member whose cached entry still says non-member (they just paid) and is
  // due for a re-check, on a day the re-check fails (Cloudflare challenge, 429,
  // 5xx). The failure starts the re-check back-off, which must not make that
  // old entry trusted again: no ads until a re-check succeeds.
  test('a failed re-check never shows a member ads', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await page.waitForFunction(() => !!localStorage.getItem('tg:user_list_state:books'));
    await page.evaluate(() => {
      const key = 'tg:user_list_state:books';
      const entry = JSON.parse(localStorage.getItem(key)!);
      entry.membership = { ...entry.membership, member: false };
      entry.checkedAt = Date.now() - 2 * 60 * 60 * 1000;
      delete entry.retryAfter;
      localStorage.setItem(key, JSON.stringify(entry));
    });
    await page.route('**/user_list_state*', (route) => route.fulfill({ status: 503, body: '' }));

    const failed = page.waitForResponse((r) => r.url().includes('/user_list_state'));
    await page.goto('/');
    expect((await failed).status()).toBe(503);
    await nav(page, 'Authors').click();
    await expect(page).toHaveURL(/\/authors/);
    await nav(page, 'Books').click();
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    await page.waitForTimeout(1500);
    expect(requests).toHaveLength(0);
    await expect(page.locator('.tg-ad-row')).toBeHidden();
  });
});
