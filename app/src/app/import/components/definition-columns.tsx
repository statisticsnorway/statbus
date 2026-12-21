"use client";

import { useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { getBrowserRestClient } from "@/context/RestClientStore";
import type { Tables } from "@/lib/database.types";

/**
 * The columns an import file may carry, read from its definition (public.import_source_column) in
 * the definition's order, shown before a file is chosen so the person knows what the file needs.
 * Only a definition that takes its dates from the file (valid_time_from = source_columns) needs
 * valid_from and valid_to; any other takes them from the job.
 */
export function DefinitionColumns({ definition }: { readonly definition: Tables<"import_definition"> }) {
  const [columns, setColumns] = useState<string[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const definitionId = definition.id;

  useGuardedEffect(
    () => {
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data, error: readError } = await client
          .from("import_source_column")
          .select("column_name")
          .eq("definition_id", definitionId)
          .order("priority");
        if (cancelled) return;
        if (readError) setError(`Could not read this import's columns: ${readError.message}`);
        else setColumns(data.map((row) => row.column_name));
      })();
      return () => {
        cancelled = true;
      };
    },
    [definitionId],
    "DefinitionColumns:load"
  );

  return (
    <div className="border rounded-md p-4 text-sm text-gray-700 space-y-2">
      {definition.valid_time_from === "source_columns" && (
        <p className="font-medium" data-definition-needs-dates="">
          This import requires valid_from and valid_to date columns in ISO format (YYYY-MM-DD).
        </p>
      )}
      {error && <p className="text-red-700">{error}</p>}
      {columns && (
        <div data-definition-columns={columns.join(",")}>
          <p className="font-medium mb-1">The file may have these columns:</p>
          <div className="flex flex-wrap gap-1">
            {columns.map((column) => (
              <span key={column} className="rounded bg-gray-100 px-1.5 py-0.5 font-mono text-xs">
                {column}
              </span>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
