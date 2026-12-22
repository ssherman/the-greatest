import { test, expect, type Locator } from '@playwright/test';
import { expectSignedIn } from '../../../support/sign-in-state';

// Signed-in items live in the account menu, not the centre links. Signing out is
// covered in auth/sign-in-state.spec.ts: doing it here would end the stored
// session the rest of this project shares.
test.describe('Books account menu, signed in', () => {
  test('the account menu lists My Books links in order and hides Members for a non-member', async ({ page }) => {
    await page.goto('/');
    await expectSignedIn(page);
    await expect(page.locator('#navbar_login_button')).toBeHidden();

    await page.locator('#books-account-menu-button').click();
    const menu = page.locator('#books-account-menu');
    await expect(menu).toBeVisible();
    await expect(menu.locator('li:not(.hidden) > a')).toHaveText([
      'Profile',
      'Lists',
      'Reading Goals',
      'Import from Goodreads',
      'My Rankings',
      'Reviews',
      'Saved Searches',
      'Recommendations',
      'Change password',
    ]);
    await expect(menu.locator('#navbar_members')).toHaveClass(/\bhidden\b/);
  });

  test('Escape closes the account menu', async ({ page }) => {
    await page.goto('/');
    await expectSignedIn(page);

    await page.locator('#books-account-menu-button').click();
    await expect(page.locator('#books-account-menu')).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(page.locator('#books-account-menu')).toBeHidden();
  });

  // The menu holds the site's only Logout, and a popover is position: fixed, so
  // on a phone held sideways its tail would sit below the fold, unscrollable.
  test('Logout can be reached on a short landscape phone screen', async ({ page }) => {
    await page.setViewportSize({ width: 844, height: 340 });
    await page.goto('/');
    await expectSignedIn(page);

    await page.locator('#books-account-menu-button').click();
    const logout = page.locator('#books-account-menu [data-auth-sign-out]');
    await expect(logout).toBeVisible();
    await logout.scrollIntoViewIfNeeded();
    await expect(logout).toBeInViewport({ ratio: 1 });
  });

  test('at 390px the brand clears the account button', async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto('/');
    await expect(page.locator('#navbar_login_button')).toHaveAttribute('data-auth-state', 'signed-in', {
      timeout: 15_000,
    });

    const button = page.locator('#books-account-menu-button');
    await expect(button).toBeVisible();
    const right = async (l: Locator) => {
      const box = (await l.boundingBox())!;
      return box.x + box.width;
    };
    const brand = page.locator('nav.navbar .navbar-start a[href="/"]');
    const firstEndItem = page.locator('nav.navbar .navbar-end > :visible').first();
    expect(await right(brand)).toBeLessThanOrEqual((await firstEndItem.boundingBox())!.x);
    expect(await right(button)).toBeLessThanOrEqual(390);
  });
});
