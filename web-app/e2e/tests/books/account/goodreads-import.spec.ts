import { test, expect, type Page } from "@playwright/test";
import { execSync } from "node:child_process";
import path from "node:path";
import { seed } from "../../../support/seed";

// Two imports, neither run by a worker. The upload is a one-row export whose
// only edition the seed already resolved, so a dev worker that picks it up
// needs no finder or AI call. The running import is made by a rake task and
// moved row by row by another, so the test decides when the page has news.
const WEB_APP = path.resolve(__dirname, "..", "..", "..", "..");
// The books-account project runs as the normal user, so the seed and cleanup
// must own their rows under that account, not the admin the tasks default to.
// The email comes from the manifest prepare wrote (the row it resolved), since
// the tasks look the user up by exact match. Call this inside a hook or a
// test, never at module load: the manifest does not exist until the seed
// project has run.
const rails = (task: string) =>
  execSync(`bin/rails "${task}"`, {
    cwd: WEB_APP,
    encoding: "utf8",
    env: { ...process.env, E2E_GOODREADS_EMAIL: seed().users.user.email },
  });

const startRunningImport = () => {
  rails("e2e:goodreads_import_cleanup");
  const out = rails("e2e:goodreads_import_running_seed").trim().split("\n").pop() ?? "{}";
  return `/my/goodreads-import/${JSON.parse(out).import_id}`;
};

const noSidewaysScroll = (page: Page) =>
  page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth);

test.describe("Books account — Goodreads import", () => {
  test.describe.configure({ mode: "serial", timeout: 120_000 });

  test.beforeAll(() => {
    rails("e2e:goodreads_import_cleanup");
    rails("e2e:goodreads_import_seed");
  });

  test.afterAll(() => {
    rails("e2e:goodreads_import_cleanup");
  });

  test("a member uploads an export and lands on its page", async ({ page }) => {
    await page.goto("/my/goodreads-import");
    await expect(page.getByRole("heading", { level: 1 })).toContainText("Goodreads");
    await expect(page.getByRole("checkbox", { name: /Email me at/ })).toBeChecked();

    await page.locator('input[type="file"]').setInputFiles(path.join(WEB_APP, "e2e", "fixtures", "goodreads_export.csv"));
    await page.getByRole("button", { name: "Import my books" }).click();

    await expect(page).toHaveURL(/\/my\/goodreads-import\/\d+$/);
    const importPath = new URL(page.url()).pathname;

    await page.goto("/my/goodreads-import");
    await expect(page.locator(`a[href="${importPath}"]`)).toBeVisible();
  });

  test("the progress page moves without a reload and turns into the summary", async ({ page }) => {
    await page.goto(startRunningImport());
    await expect(page.getByTestId("import-count")).toHaveText("1 of 4 books");
    await expect(page.getByRole("link", { name: "E2E Goodreads Import Seed" })).toBeVisible();
    await page.evaluate(() => { (window as unknown as { stillHere: boolean }).stillHere = true; });

    // The email box is saved on its own and is left alone by the updates.
    const box = page.getByRole("checkbox", { name: /Email me at/ });
    await expect(box).not.toBeChecked();
    const saved = page.waitForResponse((response) => response.request().method() === "PATCH");
    await box.check();
    expect((await saved).status()).toBe(204);

    rails("e2e:goodreads_import_step");
    await expect(page.getByTestId("import-count")).toHaveText("2 of 4 books", { timeout: 15_000 });
    await expect(page.getByTestId("import-bar")).toHaveJSProperty("value", 50);
    await expect(page.getByRole("link", { name: "E2E Goodreads Import Second" })).toBeVisible();
    await expect(box).toBeChecked();
    expect(await page.evaluate(() => (window as unknown as { stillHere: boolean }).stillHere)).toBe(true);

    await page.reload();
    await expect(page.getByRole("checkbox", { name: /Email me at/ })).toBeChecked();

    rails("e2e:goodreads_import_step[all]");
    await expect(page.getByTestId("import-totals")).toBeVisible({ timeout: 15_000 });
    await expect(page.getByRole("heading", { level: 1 })).toHaveText("Your Goodreads library is here");
    await expect(page.getByTestId("import-totals")).toContainText(/books\s*2/);
    await expect(page.getByTestId("import-totals")).toContainText(/rating\s*1/);
    await expect(page.locator('a[href^="/my/lists/"]', { hasText: "Books I Want to Read" })).toBeVisible();
    await expect(page.getByRole("link", { name: "E2E Goodreads Import Second" })).toBeVisible();

    const missing = page.getByTestId("import-missing");
    await expect(missing.getByText("E2E Nowhere")).toBeHidden();
    await missing.getByText("2 books we couldn't add").click();
    await expect(missing.getByText("E2E Nowhere")).toBeVisible();
  });

  test("both pages fit a phone", async ({ page }) => {
    await page.setViewportSize({ width: 375, height: 800 });
    await page.goto(startRunningImport());
    await expect(page.getByTestId("import-count")).toBeVisible();
    expect(await noSidewaysScroll(page)).toBe(true);

    rails("e2e:goodreads_import_step[all]");
    await expect(page.getByTestId("import-totals")).toBeVisible({ timeout: 15_000 });
    expect(await noSidewaysScroll(page)).toBe(true);
    // Added by the job since this browser last asked which lists its books are on.
    await expect(page.locator(".card", { hasText: "E2E Goodreads Import Second" }).getByRole("button")).toContainText("On 1 list");

    await page.goto("/my/goodreads-import");
    await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
    expect(await noSidewaysScroll(page)).toBe(true);
  });
});
