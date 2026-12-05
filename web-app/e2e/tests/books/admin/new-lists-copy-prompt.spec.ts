import { test, expect } from "@playwright/test";

test.describe("Books admin — ranking configuration Copy prompt", () => {
  test("copies the new-list prompt for that ranking", async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    const name = `E2E New Lists RC ${Date.now()}`;
    await page.goto("/admin/ranking_configurations/new");
    await page.locator('input[name="ranking_configuration[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Configuration" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();
    const id = page.url().match(/\/admin\/ranking_configurations\/(\d+)/)![1];

    await page.getByTestId("copy-agent-prompt").click();
    await expect(page.getByTestId("copy-agent-prompt")).toHaveText("Copied!");

    const text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("/api/mcp/admin");
    expect(text).toContain("create_admin_list");
    expect(text).toContain(`ranking_configuration_id ${id}`);
    expect(text).toContain("## Lists to add");
  });
});
