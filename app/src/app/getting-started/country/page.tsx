export const dynamic = "force-dynamic";

import React from "react";
import CountryForm from "@/app/getting-started/country/country-form";
import { getServerRestClient } from "@/context/RestClientStore";

export default async function CountryPage() {
  const client = await getServerRestClient();

  const { data: countries, error: countriesError } = await client
    .from("country")
    .select()
    .order("name");

  if (countriesError) {
    console.error("Countries fetch error:", {
      error: countriesError,
    });
  }

  const { data: settings } = await client.from("settings").select();

  // The installer asks the country once, by its code, and that code becomes
  // DEPLOYMENT_SLOT_CODE (cli/internal/installinput/country.go), which the app
  // server reads as PUBLIC_DEPLOYMENT_SLOT_CODE (docker-compose.app.yml). While no
  // country is saved, the form starts on the country whose iso_2 is that code,
  // so the user confirms what was given at install instead of choosing again.
  // Nothing is saved until the user confirms. A slot code that is no country
  // (a development slot such as "local") preselects nothing.
  const slotCode = process.env.PUBLIC_DEPLOYMENT_SLOT_CODE?.toLowerCase();
  const installedCountryId = settings?.[0]
    ? undefined
    : countries?.find((c) => c.iso_2.toLowerCase() === slotCode)?.id;

  return (
    <section className="space-y-8">
      <h1 className="text-center text-2xl">Select Installation Country</h1>
      <p>
        Select the country for this register. This is used to identify which
        businesses are domestic and which are foreign.
      </p>
      <CountryForm
        countries={countries}
        settings={settings}
        installedCountryId={installedCountryId}
      />
    </section>
  );
}
