import { test, expect } from "@playwright/test";
import { execSync } from "node:child_process";
import path from "node:path";

// The fact check Changes page: a written line, Revert, and the book's year back at the old value.
const WEB_APP = path.resolve(__dirname, "..", "..", "..", "..");
const rails = (task: string) => execSync(`bin/rails ${task}`, { cwd: WEB_APP, encoding: "utf8" });
const lastJson = (output: string) => {
  const lines = output.trim().split("\n");
  return JSON.parse(lines[lines.length - 1]);
};

let seed: { book_id: number; enrichment_id: number };

test.describe("Books admin — fact check changes", () => {
  test.beforeAll(() => {
    seed = lastJson(rails("e2e:fact_check_seed"));
  });

  test.afterAll(() => {
    rails("e2e:fact_check_cleanup");
  });

  test("reverts a written change", async ({ page }) => {
    await page.goto("/admin/enrichment_queues/fact_check");
    await page.getByTestId("changes-link").click();

    const line = page.getByTestId(`change-${seed.enrichment_id}-first_published_year`);
    await expect(line).toBeVisible();
    await expect(line).toContainText("E2E Fact Check Book");

    await page.getByTestId(`revert-${seed.enrichment_id}-first_published_year`).click();

    await expect(line).toContainText("Reverted");
    expect(lastJson(rails("e2e:fact_check_state")).first_published_year).toBe(1971);
  });
});
