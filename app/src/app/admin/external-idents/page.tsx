"use client";
import { Button } from "@/components/ui/button";
import { Plus } from "lucide-react";
import { Tables } from "@/lib/database.types";
import { useAdminForm } from "../use-admin-form";
import AdminTable, { ColumnDefinition } from "../admin-table";
import { ExternalIdentTypeForm } from "./external-idents-form";
import { useExternalIdentTypes } from "./use-external-idents";
import { useBaseData } from "@/atoms/base-data";
import AdminPageLayout from "../page-layout";
import BooleanBadge from "../boolean-badge";
import { useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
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

export default function ExternalIdentTypesPage() {
  const { externalIdentTypes, refreshExternalIdentTypes, isLoading } =
    useExternalIdentTypes();
  const { refreshBaseData } = useBaseData();
  const {
    isFormOpen,
    handleCreate,
    handleEdit,
    selectedRecord,
    formKey,
    handleOpenChange,
    handleSuccess,
  } = useAdminForm<Tables<"external_ident_type">>({
    onSuccess: () => {
      refreshExternalIdentTypes();
      refreshBaseData();
    },
  });

  // ?exemptions=<code>, the link from a unit's exempt mark: opens that type's rule with its
  // exemption list, once.
  const [exemptionsCode, setExemptionsCode] = useState<string | null>(null);
  useGuardedEffect(
    () => {
      setExemptionsCode(
        new URLSearchParams(window.location.search).get("exemptions")
      );
    },
    [],
    "ExternalIdentTypesPage:readExemptionsParam"
  );
  const openedFor = useRef<string | null>(null);
  const exemptionsType = externalIdentTypes.find(
    (type) => type.code === exemptionsCode
  );
  useGuardedEffect(
    () => {
      if (!exemptionsType || openedFor.current === exemptionsType.code) return;
      openedFor.current = exemptionsType.code;
      handleEdit(exemptionsType);
    },
    [exemptionsType, handleEdit],
    "ExternalIdentTypesPage:openExemptions"
  );

  return (
    <AdminPageLayout
      title="External Identifier Types"
      subtitle="View, create and manage external identifier types"
    >
      <div className="flex items-center justify-end mb-2">
        <Button onClick={handleCreate}>
          <Plus className="w-4 h-4" />
          Add new external ident
        </Button>
        <ExternalIdentTypeForm
          key={formKey}
          isOpen={isFormOpen}
          onOpenChange={handleOpenChange}
          externalIdentType={selectedRecord}
          onSuccess={handleSuccess}
          showExemptions={
            !!exemptionsCode && selectedRecord?.code === exemptionsCode
          }
        />
      </div>
      <div className="rounded-md border overflow-hidden">
        <AdminTable
          data={externalIdentTypes}
          columns={columns}
          onEdit={handleEdit}
          isLoading={isLoading}
        />
      </div>
    </AdminPageLayout>
  );
}
