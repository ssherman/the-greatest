import { test, expect } from "@playwright/test";

test.describe("Books admin — corrections Copy prompt", () => {
  test("the Copy prompt button puts the agent prompt on the clipboard", async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.goto("/admin/corrections");

    await page.getByTestId("copy-agent-prompt").click();
    await expect(page.getByTestId("copy-agent-prompt")).toHaveText("Copied!");

    const text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("/api/mcp/admin");
    expect(text).toContain("claim_corrections");
  });

  test("the Needs a person tab opens", async ({ page }) => {
    await page.goto("/admin/corrections");

    await page.getByTestId("status-tab-needs_human").click();

    await expect(page.getByTestId("status-tab-needs_human")).toHaveClass(/tab-active/);
    await expect(page.getByTestId("status-tab-needs_human")).toContainText("Needs a person");
  });
});
