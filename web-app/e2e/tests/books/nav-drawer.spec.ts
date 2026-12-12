import { test, expect, type Locator, type Page } from '@playwright/test';

// The books Playwright project runs Desktop Chrome, which is above the `lg`
// breakpoint where the drawer is hidden. Every test here must set a phone
// viewport explicitly or it will assert against the desktop bar instead.
const PHONE = { width: 390, height: 844 };

test.describe('Books mobile nav drawer', () => {
  test.use({ viewport: PHONE });

  test('the hamburger opens the panel', async ({ page }) => {
    await page.goto('/');

    await expect(page.locator('#books-nav-drawer-panel')).not.toBeVisible();

    await page.locator('#books-nav-drawer-button').click();

    await expect(page.locator('#books-nav-drawer-panel')).toBeVisible();
    await expect(page.locator('#books-nav-drawer-panel').getByRole('link', { name: 'Authors' })).toBeVisible();
  });

  test('Escape closes the panel', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();
    await expect(page.locator('#books-nav-drawer-panel')).toBeVisible();

    await page.keyboard.press('Escape');

    await expect(page.locator('#books-nav-drawer-panel')).not.toBeVisible();
  });

  test('the hamburger reports its expanded state', async ({ page }) => {
    await page.goto('/');

    await expect(page.locator('#books-nav-drawer-button')).toHaveAttribute('aria-expanded', 'false');

    await page.locator('#books-nav-drawer-button').click();

    await expect(page.locator('#books-nav-drawer-button')).toHaveAttribute('aria-expanded', 'true');
  });

  test('clicking a link navigates and leaves the drawer closed', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();

    await page.locator('#books-nav-drawer-panel').getByRole('link', { name: 'Authors' }).click();

    await expect(page).toHaveURL(/\/authors/);
    await expect(page.locator('#books-nav-drawer-panel')).not.toBeVisible();
  });

  // The regression test that matters. Turbo's page snapshot is cloneNode(true),
  // and the HTML spec propagates an input's *checkedness* into the clone. So
  // the outgoing page is cached with the toggle checked, and Back restores the
  // drawer open -- with the page behind it still scroll-locked by daisyUI's
  // :root:has(.drawer-toggle:checked) rule.
  test('going back does not restore an open drawer or a locked page', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();
    await page.locator('#books-nav-drawer-panel').getByRole('link', { name: 'Authors' }).click();
    await expect(page).toHaveURL(/\/authors/);

    await page.goBack();

    await expect(page.locator('#books-nav-drawer-panel')).not.toBeVisible();
    await expect(page.locator('#books-nav-drawer')).not.toBeChecked();
    // Prove the page still scrolls -- the scroll lock is the harmful half.
    await expect
      .poll(async () => page.evaluate(() => getComputedStyle(document.documentElement).overflow))
      .not.toBe('hidden');
  });

  // Measured on the current markup: tabbing past the last panel link walks to
  // BODY, then the toggle, then a link in the navbar behind the overlay. The
  // controller sets `inert` on .drawer-content to stop that.
  test('background content is inert while the drawer is open', async ({ page }) => {
    await page.goto('/');

    await expect(page.locator('.drawer-content')).not.toHaveAttribute('inert', /.*/);

    await page.locator('#books-nav-drawer-button').click();
    await expect(page.locator('#books-nav-drawer-panel')).toBeVisible();

    await expect(page.locator('.drawer-content')).toHaveAttribute('inert', '');
  });

  // The skip link sits outside .drawer-content (so it stays the first tab stop),
  // which puts it outside that inert subtree too. Measured before the fix: it was
  // tab stop 6 with the drawer open, and its z-50 rendered it above the drawer's
  // z-40 overlay. The controller inerts it by id alongside .drawer-content.
  test('the skip link is inert while the drawer is open', async ({ page }) => {
    await page.goto('/');

    await expect(page.locator('#books-skip-link')).not.toHaveAttribute('inert', /.*/);

    await page.locator('#books-nav-drawer-button').click();
    await expect(page.locator('#books-nav-drawer-panel')).toBeVisible();

    await expect(page.locator('#books-skip-link')).toHaveAttribute('inert', '');
    // It must come back when the drawer closes, or keyboard users lose it entirely.
    await page.keyboard.press('Escape');
    await expect(page.locator('#books-nav-drawer-panel')).not.toBeVisible();
    await expect(page.locator('#books-skip-link')).not.toHaveAttribute('inert', /.*/);
  });

  // `display:none` does not clear `:checked`. Without the matchMedia uncheck,
  // widening past `lg` while open leaves the panel state stuck on.
  test('crossing the lg breakpoint while open resets the drawer', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();
    await expect(page.locator('#books-nav-drawer')).toBeChecked();

    await page.setViewportSize({ width: 1280, height: 800 });

    await expect(page.locator('#books-nav-drawer')).not.toBeChecked();
    await expect(page.locator('.drawer-content')).not.toHaveAttribute('inert', /.*/);
  });

  test('the whole menu is reachable in landscape with Lists expanded', async ({ page }) => {
    await page.setViewportSize({ width: 844, height: 390 });
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();
    // The panel's <summary>, not any element reading "Lists": the My Books
    // submenu carries its own "Lists" link to /my/lists, so a bare text match
    // resolves to two elements and fails strict mode.
    await page.locator('#books-nav-drawer-panel summary', { hasText: 'Lists' }).click();

    const lastLink = page.locator('#books-nav-drawer-panel a').last();
    await lastLink.scrollIntoViewIfNeeded();

    await expect(lastLink).toBeInViewport();
  });

  test('the panel header links home', async ({ page }) => {
    await page.goto('/authors');
    await page.locator('#books-nav-drawer-button').click();

    await page.locator('#books-nav-drawer-panel header').getByRole('link', { name: 'The Greatest Books' }).click();

    await expect(page).toHaveURL(/\/$/);
  });

  test('the current page carries the ribbon and no other link does', async ({ page }) => {
    await page.goto('/authors');
    await page.locator('#books-nav-drawer-button').click();

    const current = page.locator('#books-nav-drawer-panel a[aria-current="page"]');
    await expect(current).toHaveCount(1);
    await expect(current).toHaveText('Authors');
    await expect(current).toBeVisible();
    // Lists only starts open when it holds the current page.
    await expect(page.locator('#books-nav-drawer-panel details[open]')).toHaveCount(0);
    // Measured because a ribbon that compiled away would fail silently.
    const ribbonWidth = await current.evaluate((el) => getComputedStyle(el, '::before').width);
    expect(parseFloat(ribbonWidth)).toBeGreaterThan(0);
  });

  test('a current page inside Lists opens the submenu so the ribbon shows', async ({ page }) => {
    await page.goto('/lists');
    await page.locator('#books-nav-drawer-button').click();

    await expect(page.locator('#books-nav-drawer-panel a[aria-current="page"]')).toBeVisible();
    // The desktop bar shares the partial; open there would float a dropdown over the page.
    await expect(page.locator('.navbar-center details[open]')).toHaveCount(0);
  });

  // .drawer-side is overflow-x: hidden, so a marked label that outgrows the panel
  // is clipped with no error. This is the longest one; bold pushed it 8px over.
  test('the longest current-page label still fits the panel', async ({ page }) => {
    await page.goto('/the-greatest-books/since/2000');
    await page.locator('#books-nav-drawer-button').click();

    const current = page.locator('#books-nav-drawer-panel a[aria-current="page"]');
    await expect(current).toBeVisible();
    const textRight = await current.evaluate((el) => {
      const range = document.createRange();
      range.selectNodeContents(el);
      return range.getBoundingClientRect().right;
    });
    const panel = (await page.locator('#books-nav-drawer-panel').boundingBox())!;
    expect(textRight).toBeLessThanOrEqual(panel.x + panel.width);
  });

  // Signed out, My Books is hidden and its divider has to go with it, or two
  // dividers stack with nothing between them.
  test('signed out, one divider separates the two groups', async ({ page }) => {
    await page.goto('/');
    await page.locator('#books-nav-drawer-button').click();

    await expect(page.locator('#books-nav-drawer-panel li:empty:visible')).toHaveCount(1);
  });
});

test.describe('Books header stays visible', () => {
  test('the header is still at the top of the viewport after scrolling', async ({ page }) => {
    await page.goto('/');

    const before = await page.locator('nav.navbar').boundingBox();
    expect(before?.y).toBe(0);

    await page.evaluate(() => window.scrollBy(0, 1500));

    const after = await page.locator('nav.navbar').boundingBox();
    expect(after?.y).toBe(0);
    await expect(page.locator('#navbar_login_button')).toBeInViewport();
  });

  test('the header stays visible on a phone too', async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto('/');

    await page.evaluate(() => window.scrollBy(0, 1500));

    const box = await page.locator('nav.navbar').boundingBox();
    expect(box?.y).toBe(0);
  });

  // The sidebar card on a book page is sticky in its own right. At the old
  // top-8 (32px) it sat 32px under the 64px header.
  test('the book detail sidebar card does not hide under the header', async ({ page }) => {
    await page.goto('/');
    const firstBook = page.locator('a[href^="/book/"]').first();
    await firstBook.click();
    await expect(page).toHaveURL(/\/book\//);

    await page.evaluate(() => window.scrollBy(0, 1200));

    const nav = await page.locator('nav.navbar').boundingBox();
    const card = await page.getByTestId('book-sidebar-card').boundingBox();
    expect(card!.y).toBeGreaterThanOrEqual(nav!.y + nav!.height);
  });
});

// daisyUI splits the navbar 50/50 with no navbar-center below lg, so the
// brand used to spill under the search icon on phones, and under the first
// menu link at 1024. Each group's right edge must clear the next group's left.
test.describe('Books header fits without overlapping', () => {
  const brand = (page: Page) => page.locator('nav.navbar .navbar-start a[href="/"]');
  const right = async (locator: Locator) => {
    const box = (await locator.boundingBox())!;
    return box.x + box.width;
  };
  const left = async (locator: Locator) => (await locator.boundingBox())!.x;

  for (const width of [320, 375, 393, 768]) {
    test(`the brand clears the search and login buttons at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 800 });
      await page.goto('/');

      const firstEndItem = page.locator('nav.navbar .navbar-end > :visible').first();
      expect(await right(brand(page))).toBeLessThanOrEqual(await left(firstEndItem));
      expect(await right(page.locator('#navbar_login_button'))).toBeLessThanOrEqual(width);
      await expect(brand(page)).toHaveAccessibleName('The Greatest Books');
    });
  }

  // From lg to xl the search is an icon, not a form, so measure against the
  // first visible thing on the right rather than the form.
  for (const width of [1024, 1136, 1224, 1280]) {
    test(`the brand, menu and search clear each other at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 800 });
      await page.goto('/');

      const menuItems = page.locator('nav.navbar .navbar-center > ul > li');
      expect(await right(brand(page))).toBeLessThanOrEqual(await left(menuItems.first()));
      expect(await right(menuItems.last())).toBeLessThanOrEqual(
        await left(page.locator('nav.navbar .navbar-end > :visible').first())
      );
    });
  }
});
