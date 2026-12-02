import { test, expect, rest } from "./fixtures";
import type { Page } from "@playwright/test";

/** Creates a regular user through the REST API, as the Users page's form does, and returns its id. */
async function createUser(
  page: Page,
  email: string,
  name: string
): Promise<number> {
  const response = await page.request.post("/rest/rpc/user_create", {
    data: {
      p_display_name: name,
      p_email: email,
      p_statbus_role: "regular_user",
      p_password: "E2e-delete#123!",
    },
  });
  expect(
    response.ok(),
    `user_create: ${response.status()} ${await response.text()}`
  ).toBeTruthy();
  const [user] = await rest<{ id: number }[]>(
    page,
    `user?select=id&email=eq.${encodeURIComponent(email)}`
  );
  return user.id;
}

/**
 * A short address unique to this run: the database login role is the email, and role names are cut
 * at 63 bytes, so two long addresses with the same start would name the same role.
 */
const shortEmail = (kind: string) =>
  `${kind}.${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}@e2e.statbus.org`;

/** Opens the delete dialog for the user named `name` on /admin/users, with all users listed. */
async function openDeleteDialog(page: Page, name: string) {
  await page.goto("/admin/users");
  await page.getByPlaceholder("Search by name").fill(name);
  await page
    .getByTitle(new RegExp(`^(Delete|Restore or delete) ${name}$`))
    .click();
  return page.locator("[data-user-delete-dialog]");
}

// 5vkk2h: Delete on a user removes the account when the user left no traces in the register; a
// user who left traces is not deleted: the dialog names what refers to them and offers Deactivate.
test("Delete removes a user who left no traces", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const name = `Traceless ${e2eMarker}`;
  const email = shortEmail("traceless");
  await createUser(page, email, name);
  const dialog = await openDeleteDialog(page, name);
  await expect(dialog).toContainText("left nothing in the register");
  await page.getByRole("button", { name: "Delete", exact: true }).click();
  await expect
    .poll(
      async () =>
        (
          await rest<unknown[]>(
            page,
            `user?select=id&email=eq.${encodeURIComponent(email)}`
          )
        ).length
    )
    .toBe(0);
});

test("a user who left traces is offered Deactivate, which ends their access", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const name = `Importer ${e2eMarker}`;
  const email = shortEmail("importer");
  const userId = await createUser(page, email, name);
  // The user's trace: an import job of their own.
  const [definition] = await rest<{ id: number }[]>(
    page,
    "import_definition?select=id&slug=eq.legal_unit_job_provided"
  );
  const job = await page.request.post("/rest/import_job", {
    headers: { Prefer: "return=representation" },
    data: {
      definition_id: definition.id,
      description: `e2e 5vkk2h trace ${e2eMarker}`,
      user_id: userId,
      time_frame_ident: "live",
      review: "never",
    },
  });
  expect(
    job.ok(),
    `import_job: ${job.status()} ${await job.text()}`
  ).toBeTruthy();
  const [{ id: jobId }] = (await job.json()) as { id: number }[];
  try {
    const dialog = await openDeleteDialog(page, name);
    await expect(dialog.locator("[data-user-traces]")).toContainText(
      "import_job (1)"
    );
    await page.getByRole("button", { name: "Deactivate", exact: true }).click();
    await expect
      .poll(
        async () =>
          (
            await rest<{ deleted_at: string | null }[]>(
              page,
              `user?select=deleted_at&id=eq.${userId}`
            )
          )[0]?.deleted_at
      )
      .not.toBeNull();
  } finally {
    // The user and their trace go, so the slot keeps no test accounts.
    await page.request.delete(`/rest/import_job?id=eq.${jobId}`);
    await page.request.post("/rest/rpc/user_delete", {
      data: { p_user_id: userId },
    });
  }
});
