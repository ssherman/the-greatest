import { test, expect, type Locator } from '@playwright/test';

test.describe('Books account menu, member', () => {
  test('Members appears in the account menu for a member', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-account-menu-button').click();

    const members = page.locator('#books-account-menu #navbar_members');
    await expect(members).toBeVisible();
    await expect(members.getByRole('link')).toHaveAttribute('href', '/members');
  });

  // The widths where the bug reproduced: signed in as a member, the centre links
  // used to slide under the logo anywhere from 1024 to 1223px.
  const right = async (l: Locator) => {
    const box = (await l.boundingBox())!;
    return box.x + box.width;
  };
  const left = async (l: Locator) => (await l.boundingBox())!.x;

  for (const width of [1024, 1136, 1224]) {
    test(`the brand, links and right-hand group clear each other at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 800 });
      await page.goto('/');
      await expect(page.locator('#books-account-menu-button')).toBeVisible({ timeout: 15_000 });

      const brand = page.locator('nav.navbar .navbar-start a[href="/"]');
      const items = page.locator('nav.navbar .navbar-center > ul > li');
      expect(await right(brand)).toBeLessThanOrEqual(await left(items.first()));
      expect(await right(items.last())).toBeLessThanOrEqual(
        await left(page.locator('nav.navbar .navbar-end > :visible').first())
      );
    });
  }
});
