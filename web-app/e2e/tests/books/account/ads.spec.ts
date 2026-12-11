import { test, expect, type Page } from '@playwright/test';
import { enableAds, stubAdSense } from '../../../helpers/ads';

const nav = (page: Page, name: string) =>
  page.locator('nav.navbar .navbar-center').getByRole('link', { name, exact: true });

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

  // Joining in another tab reaches this one through beginWrite(), which adopts
  // the stored entry and announces it (user-list-state:updated). The ad code
  // already in this document cannot be unloaded, so it must stop placing ads
  // and the next navigation must be a real load.
  const becomeMember = (page: Page) =>
    page.evaluate(() => {
      const key = 'tg:user_list_state:books';
      const entry = JSON.parse(localStorage.getItem(key)!);
      entry.membership = { ...entry.membership, member: true };
      localStorage.setItem(key, JSON.stringify(entry));
      (window as any).Stimulus.getControllerForElementAndIdentifier(document.body, 'user-list-state').beginWrite();
    });

  const loadAdsOnAuthors = async (page: Page, requests: string[]) => {
    await page.goto('/authors');
    await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });
    await expect.poll(() => requests.length, { timeout: 15_000 }).toBe(1);
    await page.evaluate(() => ((window as any).__marker = 1));
  };

  test('a visitor who becomes a member mid-document gets a real load and no ad row on the next click', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await loadAdsOnAuthors(page, requests);
    await becomeMember(page);

    await nav(page, 'Books').click();
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    await page.waitForFunction(() => (window as any).__marker === undefined, null, { timeout: 10_000 });
    await page.waitForLoadState('load');
    await page.waitForTimeout(1000);
    await expect(page.locator('.tg-ad-row')).toBeHidden();
    expect(requests).toHaveLength(1);
  });

  test('a visitor who becomes a member mid-document gets a real load on a visit that is not a click', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await loadAdsOnAuthors(page, requests);
    await becomeMember(page);

    await page.evaluate(() => (window as any).Turbo.visit('/'));
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    await page.waitForFunction(() => (window as any).__marker === undefined, null, { timeout: 10_000 });
    await page.waitForLoadState('load');
    await page.waitForTimeout(1000);
    await expect(page.locator('.tg-ad-row')).toBeHidden();
    expect(requests).toHaveLength(1);
  });

  // A purchase in another tab reaches this one only as a moved tg_state_mark
  // cookie: no event fires here. The click must re-decide before it is judged,
  // see the cookie has moved, and leave the document with ad code in it.
  test('a join in another tab makes the next click a real load', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await loadAdsOnAuthors(page, requests);

    const existing = (await context.cookies()).find((c) => c.name === 'tg_state_mark');
    const url = new URL(page.url());
    await context.addCookies([
      existing
        ? { ...existing, value: `other-tab-${Date.now()}` }
        : { name: 'tg_state_mark', value: `other-tab-${Date.now()}`, domain: url.hostname, path: '/' }
    ]);

    await nav(page, 'Books').click();
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    await page.waitForFunction(() => (window as any).__marker === undefined, null, { timeout: 10_000 });
  });
});
