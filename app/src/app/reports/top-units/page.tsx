import type { Metadata } from "next";
import { Suspense } from "react";
import ReportsMapPage from "../map/reports-map-page";

export const metadata: Metadata = {
  title: "Top Units",
};

/**
 * Reports → Top Units (c71es0, owner 2026-11-29 19:20): the largest or smallest units under the
 * filters, its own entry in the Reports menu. The same page as the Map, which reads its view from
 * this address (readMapUrl), so the two share their filters, the address and the toggle between them.
 */
export default function ReportsTopUnitsRoute() {
  return (
    <Suspense fallback={<div>Loading...</div>}>
      <ReportsMapPage />
    </Suspense>
  );
}
