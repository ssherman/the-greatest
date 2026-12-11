import type { BrowserContext, Page } from '@playwright/test';

const BOOKS_HOST = 'dev-new.thegreatestbooks.org';

// Outside production the ad config only renders for a visitor carrying this
// cookie, so every spec that expects ads has to opt in.
export async function enableAds(context: BrowserContext) {
  await context.addCookies([{ name: 'tg_ads_dev', value: '1', domain: BOOKS_HOST, path: '/' }]);
}

const STUB = `
window.__adsenseLoads = (window.__adsenseLoads || 0) + 1;
window.__adsPushes = window.__adsPushes || 0;
window.__adsPushAttempts = window.__adsPushAttempts || 0;
var queued = Array.isArray(window.adsbygoogle) ? window.adsbygoogle : [];
window.adsbygoogle = {
  push: function () {
    window.__adsPushAttempts += 1;
    var ins = document.querySelector('ins.adsbygoogle:not([data-adsbygoogle-status])');
    if (!ins) {
      throw new Error("All 'ins' elements in the DOM with class=adsbygoogle already have ads in them");
    }
    ins.setAttribute('data-adsbygoogle-status', 'done');
    ins.setAttribute('data-ad-status', '__FILL__');
    window.__adsPushes += 1;
  }
};
// Like the real script, drain pushes made before it loaded.
queued.forEach(function (item) { window.adsbygoogle.push(item); });
`;

// Replaces Google's script with a stub and blocks every other googlesyndication
// request. Returns the URLs of the AdSense script requests seen so far.
export async function stubAdSense(page: Page, { fill = 'filled' }: { fill?: 'filled' | 'unfilled' } = {}) {
  const requests: string[] = [];
  await page.route('**/*googlesyndication.com/**', (route) => route.abort());
  await page.route('**/pagead/js/adsbygoogle.js*', (route) => {
    requests.push(route.request().url());
    return route.fulfill({
      status: 200,
      contentType: 'application/javascript',
      body: STUB.replace('__FILL__', fill),
    });
  });
  return requests;
}
