import { test, expect } from '@playwright/test';
import { enableAds, stubAdSense } from '../../helpers/ads';

const OLD = () => String(Date.now() - 181_000);

test.describe('Books ads, signed out', () => {
  test('homepage loads AdSense with the publisher id', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect.poll(() => requests.length).toBe(1);
    expect(requests[0]).toContain('client=ca-pub-2193700692946691');
  });

  test('no ad code without the dev cookie', async ({ page }) => {
    const requests = await stubAdSense(page);
    await page.goto('/');
    await page.waitForTimeout(1500);
    expect(requests).toHaveLength(0);
  });

  test('no ad code on /membership or /privacy_policy', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    for (const path of ['/membership', '/privacy_policy']) {
      await page.goto(path);
      await page.waitForTimeout(1000);
    }
    expect(requests).toHaveLength(0);
  });

  test('AdSense loads once across soft navigations', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect.poll(() => requests.length).toBe(1);
    await page.evaluate(() => ((window as any).__marker = 1));

    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Authors', exact: true }).click();
    await expect(page).toHaveURL(/\/authors/);
    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Books', exact: true }).click();
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);

    expect(await page.evaluate(() => (window as any).__marker)).toBe(1);
    expect(await page.evaluate(() => (window as any).__adsenseLoads)).toBe(1);
    expect(requests).toHaveLength(1);
  });

  test('clicks stay soft within T', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    await page.waitForFunction(() => (window as any).__adsenseLoads === 1);
    await page.evaluate(() => ((window as any).__marker = 1));

    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Authors', exact: true }).click();
    await expect(page).toHaveURL(/\/authors/);
    expect(await page.evaluate(() => (window as any).__marker)).toBe(1);
  });

  test('the first click after T is a real load', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    await page.waitForFunction(() => (window as any).__adsenseLoads === 1);
    await page.evaluate((old) => {
      (window as any).__marker = 1;
      sessionStorage.setItem('tg:ads:last_load', old);
    }, OLD());

    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Authors', exact: true }).click();
    await expect(page).toHaveURL(/\/authors/);
    await page.waitForFunction(() => (window as any).__adsenseLoads === 1);
    expect(await page.evaluate(() => (window as any).__marker)).toBeUndefined();
  });

  test('leaving an ad page for a no-ad page is a real load', async ({ page, context }) => {
    await enableAds(context);
    const requests = await stubAdSense(page);
    await page.goto('/');
    await expect.poll(() => requests.length).toBe(1);
    await page.evaluate(() => ((window as any).__marker = 1));

    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Support', exact: true }).click();
    await expect(page).toHaveURL(/\/membership/);
    // The soft visit commits first and the real load follows; wait for the new document.
    await page.waitForFunction(() => (window as any).__marker === undefined);
    await page.waitForLoadState('load');
    expect(await page.evaluate(() => (window as any).__adsenseLoads)).toBeUndefined();
    expect(requests).toHaveLength(1);
  });
  test('one ad row appears after the 60th book and is filled', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    const row = page.locator('.tg-ad-row');
    await expect(row).toBeVisible();
    await expect(row.locator('ins[data-adsbygoogle-status="done"]')).toHaveCount(1);
    const prevIsSixtiethCard = await row.evaluate((el) => {
      const grid = el.parentElement!;
      const cards = Array.from(grid.children).filter((c) => !c.classList.contains('tg-ad-row'));
      return el.previousElementSibling === cards[59];
    });
    expect(prevIsSixtiethCard).toBe(true);
    expect(await page.locator('.tg-ad-row:visible').count()).toBe(1);
  });

  test('an unfilled ad row collapses', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page, { fill: 'unfilled' });
    await page.goto('/');
    await expect(page.locator('.tg-ad-row ins[data-ad-status="unfilled"]')).toHaveCount(1);
    const row = page.locator('.tg-ad-row');
    await expect(row).toBeHidden();
  });

  test('back navigation does not re-push a filled slot', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    const errors: string[] = [];
    page.on('pageerror', (e) => errors.push(e.message));
    page.on('console', (m) => {
      if (m.type() === 'error') errors.push(m.text());
    });
    await page.goto('/');
    await expect(page.locator('.tg-ad-row ins[data-adsbygoogle-status="done"]')).toHaveCount(1);
    // Reconnect the controller on the already-filled unit, as a DOM move would.
    // The stub counts every push attempt, including ones the controller
    // swallows, so a re-push of a filled unit shows up in the count.
    await page.evaluate(async () => {
      const row = document.querySelector('.tg-ad-row')!;
      row.replaceWith(row.cloneNode(true));
      await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    });
    await expect(page.locator('.tg-ad-row ins[data-adsbygoogle-status="done"]')).toHaveCount(1);
    await page.locator('a[href^="/book/"]').first().click();
    await expect(page).toHaveURL(/\/book\//);
    await page.goBack();
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    await expect(page.locator('a[href^="/book/"]').first()).toBeVisible();
    // Ad pages are never snapshotted, so Back fetches the homepage again and
    // its fresh, unfilled row is pushed once: a second page view, not a re-push.
    await expect.poll(() => page.evaluate(() => (window as any).__adsPushAttempts), { timeout: 3000 }).toBe(2);
    expect(await page.evaluate(() => (window as any).__adsPushes)).toBe(2);
    expect(errors.filter((e) => e.includes('already have ads'))).toEqual([]);
  });

  test('a blocked AdSense script leaves no ad row', async ({ page, context }) => {
    await enableAds(context);
    await page.route('**/*googlesyndication.com/**', (route) => route.abort());
    await page.goto('/');
    await page.locator('.tg-ad-row').evaluate((el) => el.previousElementSibling?.scrollIntoView());
    await page.waitForTimeout(1500);
    await expect(page.locator('.tg-ad-row')).toBeHidden();
  });

  // Google injects the anchor, the vignette container and ad-intent links into
  // <body>, outside our temporary row. A Turbo snapshot would clone them and a
  // back or forward visit would put them back without Google's script, so an
  // ad page is never cached: going back fetches it again.
  test('going back to an ad page fetches it instead of restoring a snapshot', async ({ page, context }) => {
    await enableAds(context);
    await stubAdSense(page);
    await page.goto('/');
    await page.waitForFunction(() => (window as any).__adsenseLoads === 1);
    await page.evaluate(() => ((window as any).__marker = 1));

    await page.locator('nav.navbar .navbar-center').getByRole('link', { name: 'Authors', exact: true }).click();
    await expect(page).toHaveURL(/\/authors/);
    const refetch = page.waitForRequest(
      (r) => new URL(r.url()).pathname === '/' && r.resourceType() === 'fetch',
      { timeout: 5_000 }
    );
    await page.goBack();
    await refetch;
    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
    // Still the same document: the back visit was soft, only uncached.
    expect(await page.evaluate(() => (window as any).__marker)).toBe(1);
  });
});
