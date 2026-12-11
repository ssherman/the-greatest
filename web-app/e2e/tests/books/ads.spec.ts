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
    await page.waitForLoadState('load');
    expect(await page.evaluate(() => (window as any).__marker)).toBeUndefined();
    expect(await page.evaluate(() => (window as any).__adsenseLoads)).toBeUndefined();
    expect(requests).toHaveLength(1);
  });
});
