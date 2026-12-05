import { test, expect } from '@playwright/test';

test.describe('Book detail page', () => {
  test('a grid card links through to a book page', async ({ page }) => {
    await page.goto('/');

    const firstCardLink = page.locator('.card h2 a').first();
    const title = (await firstCardLink.textContent())?.trim() ?? '';
    await firstCardLink.click();

    await expect(page).toHaveURL(/\/book\//);
    await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
  });

  test('legacy /books/:id redirects permanently to the slug url', async ({ page }) => {
    const response = await page.goto('/books/1');

    expect(response?.status()).toBe(200);
    await expect(page).toHaveURL(/\/book\/[^/]+$/);
  });

  test('legacy /items/:id redirects to the slug url', async ({ page }) => {
    await page.goto('/items/1');

    await expect(page).toHaveURL(/\/book\/[^/]+$/);
  });

  test('the author name links through to the author page', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const authorLink = page.locator('main a[href^="/author/"]').first();
    const name = (await authorLink.textContent())?.trim() ?? '';
    await authorLink.click();

    await expect(page).toHaveURL(/\/author\//);
    await expect(page.getByRole('heading', { level: 1, name })).toBeVisible();
  });

  test('a category links through to that category\'s filtered list', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const categoryLink = page.locator('a[href^="/the-greatest/"]').first();
    const name = (await categoryLink.textContent())?.trim() ?? '';
    await categoryLink.click();

    await expect(page).toHaveURL(/\/the-greatest\/[^/]+\/books$/);
    // Case-insensitive: category names are stored as entered ("epic") while the
    // filtered page title-cases them ("The Greatest Epic Books of All Time").
    await expect(page.getByRole('heading', { level: 1 })).toContainText(
      new RegExp(name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'),
    );
  });

  test('the origin links through to the country-filtered list', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const originLink = page.locator("[data-testid='detail-origin'] a").first();
    await originLink.click();

    await expect(page).toHaveURL(/\/the-greatest-books\/written-by\/[^/]+\/authors$/);
  });

  // The Origin value sits directly above "Original language", which for many books
  // is the very same word rendered as plain text. Without an underline the two are
  // indistinguishable and nothing marks one as clickable.
  test('the origin reads as a link rather than as plain text', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const decoration = (selector: string) =>
      page
        .locator(selector)
        .first()
        .evaluate((node) => getComputedStyle(node).textDecorationLine);

    expect(await decoration("[data-testid='detail-origin'] a")).toBe('underline');
    expect(await decoration("[data-testid='detail-original-language'] dd")).toBe('none');
  });

  test('the details card lists the book metadata', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const details = page.locator("[data-testid='book-details']");
    await expect(details).toBeVisible();
    await expect(details.getByText('Published')).toBeVisible();
    await expect(details.locator("[data-testid='detail-original-language']")).toContainText('Russian');
  });

  test('/the-greatest-books redirects to the root', async ({ page }) => {
    await page.goto('/the-greatest-books');

    await expect(page).toHaveURL(/thegreatestbooks\.org\/$/);
  });

  test('a location shows as a trail of links up to, not including, the root', async ({ page }) => {
    await page.goto('/book/headlong-hall');

    const trail = page.getByTestId('location-trail').filter({ hasText: 'E2E Scratch Town' });
    await expect(trail).toBeVisible();
    await expect(trail.getByRole('link', { name: 'E2E Scratch Region' })).toHaveAttribute('href', /e2e-scratch-region/);
    await expect(trail.getByRole('link', { name: 'E2E Scratch Country' })).toHaveCount(0);
  });

  // Reads the tags only. Dev blob keys point at the production bucket, so the
  // image itself is never fetched or rendered here.
  test('a book with a measured cover carries a summary link preview', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    await expect(page.locator('meta[property="og:image"]')).toHaveAttribute('content', /^https:\/\//);
    await expect(page.locator('meta[property="og:image:alt"]')).toHaveAttribute('content', /War and Peace/);
    await expect(page.locator('meta[name="twitter:card"]')).toHaveAttribute('content', 'summary');
    await expect(page.locator('meta[property="og:title"]')).toHaveAttribute('content', /^War and Peace by .+/);
    expect(await page.locator('meta[property="og:title"]').getAttribute('content')).not.toContain('The Greatest Books');
  });

  test('a ranked book shows its rank, score and list count', async ({ page }) => {
    await page.goto('/book/war-and-peace');

    const stats = page.getByTestId('rank-stats');
    await expect(stats).toBeVisible();
    await expect(stats.locator('.stat-value')).toHaveCount(3);

    await stats.getByRole('link', { name: 'see the lists' }).click();
    await expect(page).toHaveURL(/#lists$/);
    await expect(page.getByTestId('book-lists')).toBeInViewport();
  });

  test('the lists card is heaviest first', async ({ page }) => {
    await page.goto('/book/ulysses');

    const rows = page.locator("[data-testid='book-list-row']:visible");
    await expect(rows.first()).toBeVisible();
    const weights = await rows.evaluateAll((nodes) =>
      nodes.map((node) => {
        const raw = node.getAttribute('data-weight');
        return raw === null || raw === '' ? -1 : Number(raw);
      }),
    );

    expect(weights.length).toBeGreaterThan(1);
    for (let i = 1; i < weights.length; i++) {
      expect(weights[i]).toBeLessThanOrEqual(weights[i - 1]);
    }
  });

  test('lists past the 25th sit behind Show all', async ({ page }) => {
    await page.goto('/book/ulysses');

    const rows = page.locator("[data-testid='book-list-row']:visible");
    await expect(rows).toHaveCount(25);

    await page.getByText(/^Show all \d+ lists$/).click();
    await expect.poll(() => rows.count()).toBeGreaterThan(25);
  });
});
