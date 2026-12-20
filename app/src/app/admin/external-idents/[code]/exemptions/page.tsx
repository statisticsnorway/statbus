"use client";
import { use, useState } from "react";
import { useSearchParams } from "next/navigation";
import { mutate as globalMutate } from "swr";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { getBrowserRestClient } from "@/context/RestClientStore";
import AdminPageLayout from "../../../page-layout";
import { useExternalIdentType } from "../../use-external-ident-type";
import { Exemption, useExemptionPage } from "./use-exemptions";

const PAGE_SIZE = 50;

/**
 * A type's exemptions (public.external_ident_exemption): counted, searched by value and paged by
 * the database. Add, at the end of the search row, opens Add exemption, which records a value the rule refuses, with its reason, ahead of an
 * import; the database refuses a value that passes or is already exempt
 * (admin.external_ident_exemption_add_guard). Remove asks first and is refused, naming the unit,
 * while a unit still stores the value (public.removal_refusal).
 */
export default function ExemptionsPage({
  params,
}: {
  readonly params: Promise<{ code: string }>;
}) {
  const { code } = use(params);
  const searchParams = useSearchParams();
  const { externalIdentType } = useExternalIdentType(code);
  const typeId = externalIdentType?.id ?? null;
  const [search, setSearch] = useState(searchParams.get("search") ?? "");
  const [page, setPage] = useState(0);
  const { data, error, refresh } = useExemptionPage(
    typeId,
    search.trim(),
    page,
    PAGE_SIZE
  );
  const [newValue, setNewValue] = useState("");
  const [newReason, setNewReason] = useState("");
  const [addError, setAddError] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  // Add exemption opens from the [Add] button at the end of the search row (07z9tt check 16).
  const [addOpen, setAddOpen] = useState(false);
  const [confirmId, setConfirmId] = useState<number | null>(null);
  const [refusals, setRefusals] = useState<Record<number, string>>({});

  const changed = async () => {
    await refresh();
    await globalMutate(["/admin/external_ident_exemption/count", typeId]);
  };

  const add = async (event: React.FormEvent) => {
    event.preventDefault();
    if (typeId === null) return;
    setAdding(true);
    const client = await getBrowserRestClient();
    const { error } = await client.from("external_ident_exemption").insert({
      type_id: typeId,
      ident: newValue.trim(),
      reason: newReason.trim(),
    });
    setAdding(false);
    if (error) {
      setAddError(error.message);
      return;
    }
    setAddError(null);
    setSearch(newValue.trim());
    setPage(0);
    setNewValue("");
    setNewReason("");
    setAddOpen(false);
    await changed();
  };

  // Asked at once: a value a unit still needs is refused beside it, before any confirmation.
  const askRemove = async (exemption: Exemption) => {
    const client = await getBrowserRestClient();
    const { data, error } = await client
      .from("external_ident_exemption")
      .select("removal_refusal")
      .eq("id", exemption.id)
      .single();
    // removal_refusal is a computed field (public.removal_refusal), absent from the generated types.
    const refusal = error
      ? error.message
      : (data as unknown as { removal_refusal: string | null }).removal_refusal;
    if (refusal) {
      setRefusals((current) => ({ ...current, [exemption.id]: refusal }));
      return;
    }
    setConfirmId(exemption.id);
  };

  const remove = async (exemption: Exemption) => {
    const client = await getBrowserRestClient();
    const { error } = await client
      .from("external_ident_exemption")
      .delete()
      .eq("id", exemption.id);
    setConfirmId(null);
    if (error) {
      setRefusals((current) => ({ ...current, [exemption.id]: error.message }));
      return;
    }
    await changed();
  };

  const count = data?.count ?? 0;
  const first = count === 0 ? 0 : page * PAGE_SIZE + 1;
  const last = Math.min(count, (page + 1) * PAGE_SIZE);
  const name = externalIdentType?.name ?? code;

  return (
    <AdminPageLayout
      title="Exemptions"
      subtitle={`Values of ${name} accepted although its rule refuses them, each with its reason, who recorded it and when.`}
      crumbs={[
        { href: "/admin/external-idents", label: "External Identifier Types" },
        {
          href: `/admin/external-idents/${encodeURIComponent(code)}`,
          label: name,
        },
      ]}
    >
      <div className="flex items-center gap-4">
        <Input
          aria-label="Search by value"
          placeholder="Search by value"
          className="max-w-xs font-mono"
          value={search}
          onChange={(event) => {
            setSearch(event.target.value);
            setPage(0);
          }}
        />
        <span className="ml-auto text-sm text-gray-600" data-testid="exemption-count">
          {count === 0
            ? search.trim() === ""
              ? "No exemptions"
              : "No exemptions match"
            : `${first}–${last} of ${count} exemptions`}
        </span>
        <Button
          type="button"
          variant={addOpen ? "secondary" : "default"}
          onClick={() => setAddOpen((open) => !open)}
          aria-expanded={addOpen}
          aria-controls="add-exemption"
        >
          Add
        </Button>
      </div>
      {addOpen && (
        <form
          id="add-exemption"
          onSubmit={add}
          className="grid gap-2 rounded-md border bg-gray-50 p-3 md:grid-cols-[12rem_1fr_auto_auto] md:items-end"
          data-testid="add-exemption"
        >
          <div className="grid gap-1">
            <Label htmlFor="exemption-value" className="text-xs">
              Value
            </Label>
            <Input
              id="exemption-value"
              className="font-mono bg-white"
              value={newValue}
              onChange={(event) => setNewValue(event.target.value)}
              required
            />
          </div>
          <div className="grid gap-1">
            <Label htmlFor="exemption-reason" className="text-xs">
              Reason
            </Label>
            <Input
              id="exemption-reason"
              className="bg-white"
              placeholder="e.g. Issued by the old register, still in use"
              value={newReason}
              onChange={(event) => setNewReason(event.target.value)}
              required
            />
          </div>
          <Button type="submit" disabled={adding || typeId === null}>
            Add exemption
          </Button>
          <Button
            type="button"
            variant="outline"
            onClick={() => {
              setAddOpen(false);
              setAddError(null);
            }}
          >
            Cancel
          </Button>
          {addError && (
            <p role="alert" className="text-sm text-red-700 md:col-span-4">
              {addError}
            </p>
          )}
        </form>
      )}
      {error && (
        <p role="alert" className="text-sm text-red-700">
          {error.message}
        </p>
      )}

      <ul className="divide-y rounded-md border" data-testid="rule-exemptions">
        {(data?.rows ?? []).map((exemption) => (
          <li
            key={exemption.id}
            data-exemption={exemption.ident}
            className="grid gap-1 px-3 py-2 text-sm"
          >
            <div className="flex items-center justify-between gap-2">
              <span>
                <code className="font-mono">{exemption.ident}</code>:{" "}
                {exemption.reason}
                <span className="text-gray-500">
                  {" "}
                  (
                  {data?.userNames[exemption.edit_by_user_id] ??
                    `user ${exemption.edit_by_user_id}`}
                  , {exemption.edit_at.slice(0, 10)})
                </span>
              </span>
              {confirmId === exemption.id ? (
                <span className="flex shrink-0 items-center gap-2">
                  <span className="text-amber-700">
                    Remove {exemption.ident}?
                  </span>
                  <Button
                    type="button"
                    size="sm"
                    variant="destructive"
                    className="h-7"
                    onClick={() => remove(exemption)}
                  >
                    Remove
                  </Button>
                  <Button
                    type="button"
                    size="sm"
                    variant="outline"
                    className="h-7"
                    onClick={() => setConfirmId(null)}
                  >
                    Keep
                  </Button>
                </span>
              ) : (
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  className="h-7 shrink-0"
                  onClick={() => askRemove(exemption)}
                >
                  Remove
                </Button>
              )}
            </div>
            {refusals[exemption.id] && (
              <div className="text-red-700" role="alert">
                {refusals[exemption.id]}
              </div>
            )}
          </li>
        ))}
      </ul>

      {count > PAGE_SIZE && (
        <div className="flex items-center justify-end gap-2">
          <Button
            type="button"
            variant="outline"
            size="sm"
            disabled={page === 0}
            onClick={() => setPage(page - 1)}
          >
            Previous
          </Button>
          <span className="text-sm">
            Page {page + 1} of {Math.ceil(count / PAGE_SIZE)}
          </span>
          <Button
            type="button"
            variant="outline"
            size="sm"
            disabled={last >= count}
            onClick={() => setPage(page + 1)}
          >
            Next
          </Button>
        </div>
      )}
    </AdminPageLayout>
  );
}
