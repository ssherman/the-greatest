import { test, expect } from "@playwright/test";

test.describe("Books admin — authors", () => {
  test("lists authors and links to New Author", async ({ page }) => {
    await page.goto("/admin/authors");
    await expect(page.getByRole("heading", { name: "Authors", level: 1 })).toBeVisible();
    await expect(page.getByRole("link", { name: "New Author" })).toBeVisible();
  });

  test("creates an author and shows it", async ({ page }) => {
    const name = `Test Author ${Date.now()}`;
    await page.goto("/admin/authors");
    await page.getByRole("link", { name: "New Author" }).click();

    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();

    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();
  });

  test("adds a relationship via the author typeahead", async ({ page }) => {
    const name = `Rel Author ${Date.now()}`;
    await page.goto("/admin/authors");
    await page.getByRole("link", { name: "New Author" }).click();
    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();

    const relationshipsCard = page
      .locator(".card")
      .filter({ hasText: "Relationships" })
      .filter({ has: page.getByRole("button", { name: "+ Add" }) });
    await relationshipsCard.getByRole("button", { name: "+ Add" }).click();
    const modal = page.locator("dialog#add_author_relationship_modal");
    await expect(modal).toBeVisible();

    await modal.getByPlaceholder("Search for an author…").fill("Tolstoy");
    await modal.locator("li.cursor-pointer").first().click();
    await modal.getByRole("button", { name: "Add Relationship" }).click();

    await expect(
      page.locator("turbo-frame#author_relationships_list").getByText("Tolstoy", { exact: false })
    ).toBeVisible();
  });

  test("clicking an author row navigates to its show page", async ({ page }) => {
    await page.goto("/admin/authors");
    await page.locator("table tbody tr").first().getByRole("link").first().click();
    await expect(page.getByText("Basic Information")).toBeVisible();
  });

  test("edits an author's name", async ({ page }) => {
    const name = `E2E Edit Author ${Date.now()}`;
    await page.goto("/admin/authors/new");
    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();

    await page.getByRole("link", { name: "Edit" }).click();
    await expect(page).toHaveURL(/\/edit/);
    const updated = `E2E Updated Author ${Date.now()}`;
    await page.locator('input[name="books_author[name]"]').fill(updated);
    await page.getByRole("button", { name: "Update Author" }).click();
    await expect(page.getByRole("heading", { name: updated, level: 1 })).toBeVisible();
  });

  test("sets an author's gender", async ({ page }) => {
    const name = `E2E Gender Author ${Date.now()}`;
    await page.goto("/admin/authors/new");
    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();

    await page.getByRole("link", { name: "Edit" }).click();
    await page.locator('select[name="books_author[gender]"]').selectOption("female");
    await page.getByRole("button", { name: "Update Author" }).click();
    await expect(page.getByText("Female", { exact: true })).toBeVisible();
  });

  test("deletes an author", async ({ page }) => {
    const name = `E2E Delete Author ${Date.now()}`;
    await page.goto("/admin/authors/new");
    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();

    page.on("dialog", (d) => d.accept());
    await page.getByRole("button", { name: "Delete" }).click();
    await expect(page).toHaveURL(/\/admin\/authors$/);
  });

  test("shows the Enrichment runs card", async ({ page }) => {
    const name = `E2E Runs Author ${Date.now()}`;
    await page.goto("/admin/authors/new");
    await page.locator('input[name="books_author[name]"]').fill(name);
    await page.getByRole("button", { name: "Create Author" }).click();
    await expect(page.getByRole("heading", { name, level: 1 })).toBeVisible();

    // The card's frame loads lazily, once it scrolls into view.
    const heading = page.getByRole("heading", { name: "Enrichment runs" });
    await heading.scrollIntoViewIfNeeded();
    await expect(heading).toBeVisible();
    // A new author has no runs, or its runs show as a table.
    await expect(page.getByText("No enrichment runs.").or(page.getByRole("table").filter({ hasText: "Outcome" }))).toBeVisible();
  });
});
