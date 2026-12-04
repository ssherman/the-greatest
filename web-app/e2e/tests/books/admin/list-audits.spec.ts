import { test, expect } from "@playwright/test";

// Read-only: copies prompts and looks at pages. It never starts, finishes or
// releases an audit, and never edits a list.
test.describe("Books admin — list audits", () => {
  test("the queue page Copy prompt puts the queue prompt on the clipboard", async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.goto("/admin/list_audits");

    await page.getByTestId("copy-agent-prompt").click();
    await expect(page.getByTestId("copy-agent-prompt")).toHaveText("Copied!");

    const text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("/api/mcp/admin");
    expect(text).toContain("start_list_audit");
  });

  test("the queue page lists audits and pages through them", async ({ page }) => {
    await page.goto("/admin/list_audits");
    await expect(page.getByTestId("audit-row").first()).toBeVisible();

    // Read-only: page 2 exists only once the database holds more than 50 audits.
    const pageTwo = page.locator('nav.pagy a[href*="page=2"]').first();
    test.skip((await pageTwo.count()) === 0, "one page of audits in this database");

    await pageTwo.click();
    await expect(page).toHaveURL(/[?&]page=2\b/);
    await expect(page.getByTestId("audit-row").first()).toBeVisible();
  });

  test("a list's admin page copies a prompt naming that list", async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.goto("/admin/lists");
    const link = page.getByTestId("list-name-link").first();
    const name = (await link.innerText()).trim();
    await link.click();

    await page.getByTestId("copy-list-audit-prompt").click();
    await expect(page.getByTestId("copy-list-audit-prompt")).toHaveText("Copied!");

    const text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("start_list_audit");
    expect(text).toContain(name);
  });
});
