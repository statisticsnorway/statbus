"use client";
import { useState } from "react";
import { useAtomValue } from "jotai";
import useSWR from "swr";
import { restClientAtom } from "@/atoms/rest-client";
import { RegionsHeader } from "./regions-header";
import { TableResultCount } from "@/components/table/table-result-count";
import TablePagination from "../../components/table/table-pagination";
import RegionTable from "./region-table";
import useRegion from "./use-region";
import TableFilters from "./region-table-filters";
import { RegionsDownloadMenu } from "./regions-download-menu";
import { RegionKindsExplained } from "./region-kinds";
import { TopBarWidth } from "@/components/top-bar-width";

export default function RegionPage() {
  const client = useAtomValue(restClientAtom);
  const { data, pagination, setPagination, queries, setQueries, refresh } = useRegion();
  // Whether any region has a centre. The page is simple until one has (owner 2026-11-26, 5yxn4w):
  // then it opens with Coordinates on, and the Map, drawn from those centres, is offered.
  const { data: anyCentre, mutate: recheckCentres } = useSWR(client ? ["regions:any-centre"] : null, async () => {
    const { data: rows, error } = await client!.from("region").select("id").not("latitude", "is", null).limit(1);
    if (error) throw error;
    return (rows ?? []).length > 0;
  });
  // The person's own choice; until they make one, the data decides.
  const [chosen, setChosen] = useState<boolean | null>(null);
  const showCoordinates = chosen ?? anyCentre ?? false;
  // The download holds every region, whatever the filters show.
  const { data: totalRegions } = useSWR(client ? ["regions:total"] : null, async () => {
    const { count, error } = await client!.from("region").select("id", { count: "exact", head: true });
    if (error) throw error;
    return count;
  });

  return (
    <main className="flex w-full flex-col py-8 md:py-12">
      {/* The title row is as wide as the top bar, so the List | Map toggle stands under the menu
          (em68v2, owner 2026-11-29 18:49); the table below keeps its narrow column. */}
      <TopBarWidth>
        <RegionsHeader view="list" mapOffered={showCoordinates && anyCentre === true} />
      </TopBarWidth>
      <section className="mx-auto w-full max-w-5xl space-y-3">
        <TableFilters
          setQueries={setQueries}
          setPagination={setPagination}
          queries={queries}
          showCoordinates={showCoordinates}
          setShowCoordinates={setChosen}
        />
        {/* What each region's kind means (5necw2), above the list that shows it. */}
        <RegionKindsExplained />
        <div className="rounded-md border overflow-hidden">
          <RegionTable
            regions={data?.regions ?? []}
            onChanged={() => {
              refresh();
              void recheckCentres();
            }}
            showCoordinates={showCoordinates}
          />
        </div>
        <div className="lg:grid lg:grid-cols-3 items-center justify-center text-xs text-gray-500">
          <TableResultCount
            pagination={pagination}
            total={data?.count ?? 0}
            className="hidden lg:inline-block"
          />
          <TablePagination
            pagination={pagination}
            setPagination={setPagination}
            total={data?.count ?? 0}
          />
          {/* All regions in the upload's columns, to edit and upload again (5yxn4w); bottom right,
              where the search list has its Download. */}
          <div className="flex justify-end">
            <RegionsDownloadMenu rows={totalRegions ?? null} />
          </div>
        </div>
      </section>
    </main>
  );
}
