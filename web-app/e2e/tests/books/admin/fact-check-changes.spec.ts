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

let seed: { book_id: number; enrichment_id: number; request_id: number };

test.describe("Books admin — fact check changes", () => {
  test.beforeAll(() => {
    seed = lastJson(rails("e2e:fact_check_seed"));
  });

  test.afterAll(() => {
    rails("e2e:fact_check_cleanup");
  });

  test("lists the written line by default and the held line under Held, without Revert", async ({ page }) => {
    await page.goto("/admin/fact_check_changes");
    await expect(page.getByTestId(`change-${seed.enrichment_id}-first_published_year`)).toBeVisible();
    await expect(page.getByTestId(`change-${seed.enrichment_id}-subtitle`)).toHaveCount(0);

    await page.getByRole("link", { name: "Held" }).click();
    const held = page.getByTestId(`change-${seed.enrichment_id}-subtitle`);
    await expect(held).toBeVisible();
    await expect(held).toContainText("A Held Subtitle");
    await expect(page.getByRole("button", { name: "Revert" })).toHaveCount(0);
  });

  test("the queue-row link opens the fact check queue on that request only", async ({ page }) => {
    await page.goto("/admin/fact_check_changes");
    await page.getByTestId(`change-${seed.enrichment_id}-first_published_year`).getByRole("link", { name: "Queue row" }).click();

    await expect(page).toHaveURL(/\/admin\/enrichment_queues\/fact_check/);
    const rows = page.getByTestId("request-row");
    await expect(rows).toHaveCount(1);
    await expect(rows).toHaveAttribute("data-request-id", String(seed.request_id));
  });

  test("another queue has no Changes link", async ({ page }) => {
    await page.goto("/admin/enrichment_queues/origin");
    await expect(page.getByTestId("changes-link")).toHaveCount(0);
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
