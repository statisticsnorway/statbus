"use client";
import { useBaseData } from "@/atoms/base-data";
import {
  useStatisticalUnitDetails,
  useStatisticalUnitHierarchy,
  useStatisticalUnitStats,
} from "@/components/statistical-unit-details/use-unit-details";
import { StatTotalLine } from "@/components/statistical-unit-hierarchy/stat-total-line";
import { establishmentValues } from "@/components/statistical-unit-hierarchy/total-formula";
import Loading from "@/components/statistical-unit-details/loading";
import UnitNotFound from "@/components/statistical-unit-details/unit-not-found";
import { Tables } from "@/lib/database.types";
import { useActionState } from "react";
import { EditableFieldWithMetadata } from "@/components/form/editable-field-with-metadata";
import { useUnitQualityMarks } from "@/components/statistical-unit-details/use-unit-quality-marks";
import { QualityMark } from "@/components/statistical-unit-details/quality-mark";
import { qualityMarkKey } from "@/lib/quality-marks";
import { updateStatisticalVariables } from "../update-legal-unit-server-actions";
import { InfoBox } from "@/components/info-box";
import { useClientReady } from "@/hooks/use-client-ready";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

export default function StatisticalVariablesForm({
  id,
}: {
  readonly id: string;
}) {
  const { statDefinitions } = useBaseData();
  const qualityMarks = useUnitQualityMarks(id, "legal_unit");
  const { data, isLoading, error, revalidate } = useStatisticalUnitDetails(
    id,
    "legal_unit"
  );
  const stats = data?.legal_unit?.[0].stat_for_unit;
  // The totals (Σ) under the own values, and the establishments the Links tree reads them from.
  const { data: unitStats } = useStatisticalUnitStats(id, "legal_unit");
  const { hierarchy } = useStatisticalUnitHierarchy(id, "legal_unit");
  const hierarchyUnit = hierarchy?.enterprise?.legal_unit?.find(
    (lu) => lu.id === parseInt(id, 10)
  );
  const [statsState, statsAction] = useActionState(
    updateStatisticalVariables.bind(null, id, "legal_unit"),
    null
  );
  const isClient = useClientReady();
  useGuardedEffect(
    () => {
      if (statsState?.status === "success") {
        revalidate();
      }
    },
    [statsState, revalidate],
    "StatisticalVariablesForm:revalidateAfterUpdate"
  );
  if (!isClient) {
    return <Loading />;
  }
  if (error || (!isLoading && !data)) {
    return <UnitNotFound />;
  }
  return (
    <div>
      {data?.legal_unit?.[0].status?.used_for_counting === false && (
        <InfoBox>
          <p className="text-sm">
            This unit has status{" "}
            <strong>{data?.legal_unit?.[0].status?.name}</strong>, therefore the
            statistical variables are not included in aggregates.
          </p>
        </InfoBox>
      )}
      {statDefinitions.map(
        (statDefinition: Tables<"stat_definition_enabled">) => {
          const stat = stats?.find(
            (s) => s.stat_definition_id === statDefinition.id
          );
          const value =
            stat?.value_int ?? stat?.value_float ?? stat?.value_string;
          const total = unitStats?.stats_summary?.[statDefinition.code!];
          const own = stat?.value_int ?? stat?.value_float ?? undefined;
          return (
            <div
              key={statDefinition.code}
              data-stat-variable={statDefinition.code}
            >
              <EditableFieldWithMetadata
                key={statDefinition.code}
                label={statDefinition.name ?? statDefinition.code!}
                fieldId={statDefinition.code!}
                fieldName={`value_${statDefinition.type}`}
                value={value || ""}
                response={statsState}
                formAction={statsAction}
                hiddenFields={{ stat_definition_id: statDefinition.id! }}
                qualityMark={
                  <QualityMark
                    findings={qualityMarks.get(
                      qualityMarkKey({
                        field: "stat",
                        statDefinitionId: statDefinition.id!,
                      })
                    )}
                  />
                }
                metadata={stat}
                editSource={{
                  table: "stat_for_unit",
                  match: {
                    legal_unit_id: parseInt(id, 10),
                    stat_definition_id: statDefinition.id!,
                  },
                  column: `value_${statDefinition.type}`,
                }}
              />
              {/* px-2: the field's own padding (EditableFieldWithMetadata's p-2), so Σ starts
                  at the input's left edge. */}
              <div className="px-2">
                <StatTotalLine
                  unitType="legal_unit"
                  statDefinition={statDefinition}
                  own={typeof own === "number" ? own : undefined}
                  total={total && "sum" in total ? total.sum : undefined}
                  establishmentValues={
                    hierarchyUnit && statDefinition.id !== null
                      ? establishmentValues(hierarchyUnit, statDefinition.id)
                      : []
                  }
                />
              </div>
            </div>
          );
        }
      )}
    </div>
  );
}
