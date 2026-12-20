"use client";
import { Button } from "@/components/ui/button";
import { Plus } from "lucide-react";
import { Tables } from "@/lib/database.types";
import AdminTable, { ColumnDefinition } from "../admin-table";
import { useExternalIdentTypes } from "./use-external-idents";
import Link from "next/link";
import { useRouter } from "next/navigation";
import AdminPageLayout from "../page-layout";
import BooleanBadge from "../boolean-badge";
import { ruleFormFromExpression, ruleSummary } from "./value-rule";

const columns: ColumnDefinition<Tables<"external_ident_type">>[] = [
  { key: "name", header: "Name" },
  { key: "code", header: "Code" },
  {
    key: "description",
    header: "Description",
    className: "whitespace-normal max-w-52",
  },
  {
    key: "shape",
    header: "Type",
    render: (record) =>
      record.shape === "hierarchical" && record.labels
        ? `hierarchical: ${record.labels}`
        : record.shape,
  },
  {
    key: "value_expression",
    header: "Value rule",
    // The rule's one-line summary, as the editor shows a saved rule.
    render: (record) => (
      <span className="text-xs" data-testid="value-rule-summary">
        {ruleSummary(
          ruleFormFromExpression(record.value_expression),
          record.check_function ?? ""
        )}
      </span>
    ),
  },
  { key: "priority", header: "Priority" },
  {
    key: "enabled",
    header: "Enabled",
    render: (record) => <BooleanBadge value={record.enabled} />,
  },
];

/** The identifier types; each opens on its own page (./[code]), where its rule is set. */
export default function ExternalIdentTypesPage() {
  const router = useRouter();
  const { externalIdentTypes, isLoading } = useExternalIdentTypes();

  return (
    <AdminPageLayout
      title="External Identifier Types"
      subtitle="View, create and manage external identifier types"
    >
      <div className="flex items-center justify-end mb-2">
        <Button asChild>
          <Link href="/admin/external-idents/new">
            <Plus className="w-4 h-4" />
            Add new external ident
          </Link>
        </Button>
      </div>
      <div className="rounded-md border overflow-hidden">
        <AdminTable
          data={externalIdentTypes}
          columns={columns}
          onEdit={(record) =>
            router.push(
              `/admin/external-idents/${encodeURIComponent(record.code)}`
            )
          }
          isLoading={isLoading}
        />
      </div>
    </AdminPageLayout>
  );
}
