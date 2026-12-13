import { test, expect } from "@playwright/test";

test.describe("Books admin — unapproved lists prompts", () => {
  test("the lists page copies the queue prompt and the new lists prompt", async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.goto("/admin/lists");

    await page.getByTestId("copy-unapproved-lists-prompt").click();
    await expect(page.getByTestId("copy-unapproved-lists-prompt")).toHaveText("Copied!");
    let text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("claim_unapproved_lists");

    const newPrompt = page.getByTestId("copy-new-lists-prompt");
    await expect(newPrompt).toBeVisible();
    await newPrompt.click();
    await expect(newPrompt).toHaveText("Copied!");
    text = await page.evaluate(() => navigator.clipboard.readText());
    expect(text).toContain("create_admin_list");
  });

  test("an unapproved list's page offers the one-list prompt, not the audit prompt", async ({ page }) => {
    // Seeded by bin/rails e2e:prepare: an unapproved list the queue could claim.
    await page.goto("/admin/lists?status=unapproved&q=E2E+Unapproved+Queue+List");
    await page.getByRole("link", { name: "E2E Unapproved Queue List" }).first().click();

    await expect(page.getByRole("button", { name: "Copy unapproved list prompt" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Copy audit prompt" })).toHaveCount(0);
  });
});
