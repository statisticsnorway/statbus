import type { Metadata } from "next";
import { Suspense } from "react";
import TopUnitsPage from "./top-units-page";

export const metadata: Metadata = {
  title: "Top Units",
};

export default function TopUnitsRoute() {
  return (
    <Suspense fallback={<div>Loading...</div>}>
      <TopUnitsPage />
    </Suspense>
  );
}
