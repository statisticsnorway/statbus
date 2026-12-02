"use client";
import { useBaseData } from "@/atoms/base-data";
import { useStatisticalUnitStats } from "@/components/statistical-unit-details/use-unit-details";
import Loading from "@/components/statistical-unit-details/loading";
import UnitNotFound from "@/components/statistical-unit-details/unit-not-found";
import { DisplayFormField } from "@/components/form/display-field";
import { useClientReady } from "@/hooks/use-client-ready";
import { StatTotalLine } from "@/components/statistical-unit-hierarchy/stat-total-line";

export default function StatisticalVariablesForm({
  id,
}: {
  readonly id: string;
}) {
  const { statDefinitions } = useBaseData();
  const { data, isLoading, error } = useStatisticalUnitStats(id, "enterprise");
  const isClient = useClientReady();

  if (!isClient) {
    return <Loading />;
  }
  if (error || (!isLoading && !data)) {
    return <UnitNotFound />;
  }
  return (
    <form className="space-y-4">
      {statDefinitions.map((statDefinition) => {
        const metric = data?.stats_summary?.[statDefinition.code];
        const value = metric && "sum" in metric ? metric.sum : undefined;
        return (
          <div
            key={statDefinition.code}
            data-stat-variable={statDefinition.code}
          >
            <DisplayFormField
              label={statDefinition.name ?? statDefinition.code!}
              name={`stats.${statDefinition.code}`}
              value={value}
            />
            <StatTotalLine
              unitType="enterprise"
              statDefinition={statDefinition}
              total={value}
            />
          </div>
        );
      })}
    </form>
  );
}
