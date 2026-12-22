import { test, expect, type Page } from '@playwright/test';
import { credentials } from '../../../support/sign-in';
import { expectSignedIn } from '../../../support/sign-in-state';

// Firebase is stubbed throughout: these must never change the password of a
// real account in the shared production project.

type FirebaseCall = { method: string; body: Record<string, unknown> };
type Reply = { error: string } | 'abort' | undefined;

// The SDK decodes the ID token for its expiry, so it has to be a well-formed JWT.
function fakeIdToken(): string {
  const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  return [
    encode({ alg: 'none', typ: 'JWT' }),
    encode({ sub: 'e2e-uid', user_id: 'e2e-uid', iat: now, exp: now + 3600 }),
    'signature',
  ].join('.');
}

async function stubFirebase(page: Page, replies: Record<string, Reply> = {}): Promise<FirebaseCall[]> {
  const calls: FirebaseCall[] = [];
  const tokens = { idToken: fakeIdToken(), refreshToken: 'e2e-refresh', expiresIn: '3600', localId: 'e2e-uid' };
  const success: Record<string, object> = {
    signInWithPassword: { ...tokens, registered: true },
    lookup: { users: [{ localId: 'e2e-uid', email: credentials('USER').email, providerUserInfo: [] }] },
    update: tokens,
    sendOobCode: { email: credentials('USER').email },
  };

  await page.route('https://identitytoolkit.googleapis.com/v1/accounts:*', async (route) => {
    const request = route.request();
    // Playwright answers the CORS preflight itself for fulfilled routes.
    const method = new URL(request.url()).pathname.split(':').pop()!;
    calls.push({ method, body: request.postDataJSON() });

    const reply = replies[method];
    if (reply === 'abort') return route.abort();
    const headers = { 'access-control-allow-origin': '*' };
    if (reply) {
      return route.fulfill({ status: 400, headers, json: { error: { code: 400, message: reply.error } } });
    }
    return route.fulfill({ status: 200, headers, json: success[method] });
  });

  return calls;
}

const form = (page: Page) => page.getByTestId('change-password-form');
const current = (page: Page) => form(page).getByLabel('Current password');
const next = (page: Page) => form(page).getByLabel('New password');
const submit = (page: Page) => form(page).getByRole('button', { name: 'Change password' });

async function change(page: Page, from = 'old-password', to = 'new-password'): Promise<void> {
  await current(page).fill(from);
  await next(page).fill(to);
  await submit(page).click();
}

test.describe('Change password', () => {
  test('changes the password and keeps the reader signed in', async ({ page }) => {
    const calls = await stubFirebase(page);
    const railsSignIns: string[] = [];
    page.on('request', (request) => {
      if (request.url().includes('/auth/sign_')) railsSignIns.push(request.url());
    });
    await page.goto('/my/password');

    await change(page);

    await expect(page.getByRole('status')).toHaveText('Your password has been changed.');
    await expect(current(page)).toHaveValue('');
    await expect(next(page)).toHaveValue('');
    expect(calls.find((call) => call.method === 'signInWithPassword')?.body).toMatchObject({
      email: credentials('USER').email,
      password: 'old-password',
    });
    expect(calls.find((call) => call.method === 'update')?.body).toMatchObject({ password: 'new-password' });
    expect(railsSignIns).toEqual([]);

    await page.reload();
    await expectSignedIn(page);
    await expect(form(page)).toBeVisible();
  });

  test('says so when the current password is wrong, and changes nothing', async ({ page }) => {
    const calls = await stubFirebase(page, { signInWithPassword: { error: 'INVALID_LOGIN_CREDENTIALS' } });
    await page.goto('/my/password');

    await change(page);

    await expect(page.getByRole('status')).toHaveText('Your current password is incorrect.');
    await expect(submit(page)).toBeEnabled();
    expect(calls.map((call) => call.method)).not.toContain('update');
  });

  const failures: [string, Record<string, Reply>, string][] = [
    ['the new password is refused', { update: { error: 'WEAK_PASSWORD' } }, 'Password must be at least 6 characters.'],
    [
      'there were too many attempts',
      { signInWithPassword: { error: 'TOO_MANY_ATTEMPTS_TRY_LATER' } },
      'Too many failed attempts. Please try again later.',
    ],
    ['the network fails', { signInWithPassword: 'abort' }, 'Something went wrong. Please try again.'],
  ];
  for (const [name, replies, message] of failures) {
    test(`explains it when ${name}`, async ({ page }) => {
      await stubFirebase(page, replies);
      await page.goto('/my/password');

      await change(page);

      await expect(page.getByRole('status')).toHaveText(message);
      await expect(submit(page)).toBeEnabled();
    });
  }

  test('recovers when the Firebase bundle does not load', async ({ page }) => {
    await page.route('**/firebase-auth*.js', (route) => route.abort());
    await page.goto('/my/password');

    await change(page);

    await expect(page.getByRole('status')).toHaveText('Something went wrong. Please try again.');
    await expect(submit(page)).toBeEnabled();
  });

  test('sends passwords exactly as typed, spaces included', async ({ page }) => {
    const calls = await stubFirebase(page);
    await page.goto('/my/password');

    await change(page, ' old pass ', ' new pass ');

    await expect(page.getByRole('status')).toHaveText('Your password has been changed.');
    expect(calls.find((call) => call.method === 'signInWithPassword')?.body.password).toBe(' old pass ');
    expect(calls.find((call) => call.method === 'update')?.body.password).toBe(' new pass ');
  });

  test('emails a reset link to the account address', async ({ page }) => {
    const calls = await stubFirebase(page);
    const { email } = credentials('USER');
    await page.goto('/my/password');

    await form(page).getByRole('button', { name: 'Email me a reset link' }).click();

    await expect(page.getByRole('status')).toHaveText(
      `We sent a reset link to ${email}. Check your junk folder if it doesn't arrive.`
    );
    expect(calls).toHaveLength(1);
    expect(calls[0]).toMatchObject({ method: 'sendOobCode', body: { requestType: 'PASSWORD_RESET', email } });
  });

  test('Show reveals the new password and Hide covers it again', async ({ page }) => {
    await page.goto('/my/password');

    await form(page).getByRole('button', { name: 'Show' }).click();
    await expect(next(page)).toHaveAttribute('type', 'text');
    await form(page).getByRole('button', { name: 'Hide' }).click();
    await expect(next(page)).toHaveAttribute('type', 'password');
  });

  // Turbo blanks password inputs in the copy it keeps for Back, but a revealed
  // password is a text input, which it would keep.
  test('a revealed password is gone after leaving and coming back', async ({ page }) => {
    await page.goto('/my/password');
    await next(page).fill('half-typed-secret');
    await form(page).getByRole('button', { name: 'Show' }).click();

    await page.locator('nav.navbar .navbar-start a[href="/"]').click();
    await expect(page).toHaveURL(/\.org\/$/);
    await page.goBack();

    await expect(submit(page)).toBeEnabled();
    await expect(next(page)).toHaveAttribute('type', 'password');
    await expect(next(page)).toHaveValue('');
  });
});

test.describe('Change password without JavaScript', () => {
  test.use({ javaScriptEnabled: false });

  test('the form cannot be submitted, so no password can reach the URL', async ({ page }) => {
    await page.goto('/my/password');

    await expect(submit(page)).toBeDisabled();
    // A browser only puts named inputs in the URL, so even a forced submit is safe.
    for (const input of [current(page), next(page)]) {
      expect(await input.getAttribute('name')).toBeNull();
    }
  });
});
