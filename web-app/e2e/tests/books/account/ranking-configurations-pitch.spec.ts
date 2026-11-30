import { test, expect } from '@playwright/test';

// Custom rankings are members-only. The books-account project's E2E user is
// never a member (`bin/rails e2e:prepare` cancels its memberships), so this
// is the non-member view: a pitch with a membership link, no "New ranking",
// and a redirect with the members message from the create page. The member
// flow lives in tests/books/member/ranking-configurations.spec.ts.

test.describe('My rankings for a non-member', () => {
  test('/my/rankings pitches membership and offers no way to create', async ({ page }) => {
    await page.goto('/my/rankings');

    const pitch = page.getByTestId('rankings-pitch');
    await expect(pitch).toBeVisible();
    await expect(pitch.getByRole('link', { name: 'Become a member' })).toHaveAttribute('href', /\/membership$/);
    await expect(page.getByRole('link', { name: 'New ranking' })).toHaveCount(0);
  });

  test('/my/rankings/new sends a non-member back with the members message', async ({ page }) => {
    await page.goto('/my/rankings/new');

    await expect(page).toHaveURL(/\/my\/rankings$/);
    await expect(page.getByText('Become a member to keep tuning this ranking.')).toBeVisible();
  });
});

test.describe('My rankings signed out', () => {
  // A new context inherits the project's storageState; clear it explicitly.
  test.use({ storageState: { cookies: [], origins: [] } });

  test('shows the pitch with a sign-in button', async ({ page }) => {
    await page.goto('/my/rankings');

    await expect(page.getByTestId('rankings-pitch')).toBeVisible();
    await expect(page.getByTestId('rankings-pitch-sign-in')).toBeVisible();
  });
});
