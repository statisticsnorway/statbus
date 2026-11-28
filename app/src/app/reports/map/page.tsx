import type { Metadata } from "next";
import { Suspense } from "react";
import ReportsMapPage from "./reports-map-page";

export const metadata: Metadata = {
  title: "Map",
};

export default function ReportsMapRoute() {
  return (
    <Suspense fallback={<div>Loading...</div>}>
      <ReportsMapPage />
    </Suspense>
  );
}
