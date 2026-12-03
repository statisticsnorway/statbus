"use client";

import { TableHead, TableHeader, TableRow } from "@/components/ui/table";
import SortableTableHead from "@/app/search/components/sortable-table-head";
import { ColumnSelectorButton } from "@/app/search/components/column-selector-button";
import { statDefinitionsAtom, externalIdentTypesAtom } from "@/atoms/base-data";
import { useAtomValue } from "jotai";
import { Button } from "@/components/ui/button";
import { ChevronLeft, ChevronRight } from "lucide-react";
import { useTableColumnsManager } from "@/atoms/search"; // Updated import
import { TableColumn } from "../search.d";
import { Tables } from "@/lib/database.types";

interface StatisticalUnitTableHeaderProps {
  regionLevel: number;
  setRegionLevel: (level: number) => void;
  maxRegionLevel: number;
}

export function StatisticalUnitTableHeader({
  regionLevel,
  setRegionLevel,
  maxRegionLevel,
}: StatisticalUnitTableHeaderProps) {
  const statDefinitions = useAtomValue(statDefinitionsAtom);
  const externalIdentTypes = useAtomValue(externalIdentTypesAtom);
  const { visibleColumns, headerRowSuffix, headerCellSuffix } =
    useTableColumnsManager();

  return (
    <TableHeader className="bg-gray-50">
      <TableRow key={`h-row-${headerRowSuffix}`}>
        {visibleColumns.map((column: TableColumn) => {
          switch (column.code) {
            case "name":
              return (
                <SortableTableHead
                  name="name"
                  label="Name"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  className="sticky left-0 z-[1] bg-gray-50"
                  data-pinned-edge="left"
                >
                  {/* The identifier codes only, as an import file names its columns; the
                      Identifiers filter shows each type's name with its code. */}
                  <small className="flex">
                    {externalIdentTypes.map(
                      ({ code }: Tables<"external_ident_type_enabled">, i) => (
                        <span
                          key={code ?? i}
                          data-ident-code={code ?? undefined}
                        >
                          {i > 0 && <span className="mx-1">|</span>}
                          {code}
                        </span>
                      )
                    )}
                  </small>
                </SortableTableHead>
              );
            case "activity_section":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Activity Section
                </TableHead>
              );
            case "top_region":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Top Region
                </TableHead>
              );
            case "region":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell *:align-middle"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="physical_region_path"
                  label="Region"
                >
                  <small className="flex items-center whitespace-nowrap">
                    <Button
                      variant="ghost"
                      disabled={regionLevel === 1}
                      onClick={() => setRegionLevel(regionLevel - 1)}
                      className="h-4 w-4"
                      size="icon"
                    >
                      <ChevronLeft />
                    </Button>
                    <span title="Region level">Level {regionLevel}</span>
                    <Button
                      variant="ghost"
                      disabled={regionLevel === maxRegionLevel}
                      onClick={() => setRegionLevel(regionLevel + 1)}
                      className="h-4 w-4"
                      size="icon"
                    >
                      <ChevronRight />
                    </Button>
                  </small>
                </SortableTableHead>
              );
            case "statistic":
              if (column.type === "Adaptable" && column.stat_code) {
                // Retrieve the matching stat definition based on stat_code
                const statDefinition = statDefinitions.find(
                  (statDefinition: Tables<"stat_definition_enabled">) =>
                    statDefinition.code === column.stat_code
                );

                return (
                  statDefinition && (
                    <SortableTableHead
                      key={`h-cell-${headerCellSuffix(column)}`}
                      className="text-right hidden lg:table-cell *:capitalize"
                      name={statDefinition.code!}
                      label={statDefinition.name!}
                    />
                  )
                );
              }
            case "unit_counts":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Unit Counts
                </TableHead>
              );

            case "sector":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="sector_path"
                  label="Sector"
                />
              );
            case "legal_form":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="legal_form_code"
                  label="Legal Form"
                />
              );
            case "activity":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="primary_activity_category_path"
                  label="Activity Category"
                />
              );
            case "secondary_activity":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="secondary_activity_category_path"
                  label="Secondary Activity"
                />
              );
            case "physical_address":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Address
                </TableHead>
              );
            case "physical_country_iso_2":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Country
                </TableHead>
              );
            case "domestic":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Domestic
                </TableHead>
              );
            case "birth_date":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="birth_date"
                  label="Birth Date"
                />
              );
            case "death_date":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="death_date"
                  label="Death Date"
                />
              );
            case "status":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Status
                </TableHead>
              );
            case "unit_size":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Unit Size
                </TableHead>
              );
            case "data_sources":
              return (
                <TableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                >
                  Data Sources
                </TableHead>
              );
            case "last_edit":
              return (
                <SortableTableHead
                  className="text-left hidden lg:table-cell"
                  key={`h-cell-${headerCellSuffix(column)}`}
                  name="last_edit_at"
                  label="Last Edit"
                  defaultDirection="desc.nullslast"
                />
              );
          }
        })}
        <TableHead
          className="sticky right-0 bg-gray-50 px-1 text-right"
          data-pinned-edge="right"
        >
          <ColumnSelectorButton />
        </TableHead>
      </TableRow>
    </TableHeader>
  );
}
