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
});
