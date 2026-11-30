/**
 * The installation's mark at the top left (p9xte6, owner 2026-11-29 14:25-14:42): the configured
 * country's flag (its SVG) with StatBus's logo as a superscript, and the installation's name, all
 * leading to the start page. Rendered statically; the runtime config and country are mocked.
 */
import { renderToStaticMarkup } from "react-dom/server";
import { Provider, createStore } from "jotai";

const mockConfig = { deploymentSlotName: "" };
jest.mock("@/lib/statbus-config", () => ({ statbusConfig: mockConfig }));
const mockCountry: { current: { name: string; iso_2: string } | null } = { current: null };
jest.mock("@/atoms/getting-started", () => {
  const { atom } = require("jotai");
  return { installationCountryAtom: atom(() => mockCountry.current) };
});
jest.mock("@/atoms/auth", () => {
  const { atom } = require("jotai");
  return { isAuthenticatedStrictAtom: atom(false), currentUserAtom: atom(null), useAuth: () => ({}) };
});
jest.mock("@/atoms/base-data", () => ({ useBaseData: () => ({ hasStatisticalUnits: false }) }));
jest.mock("@/atoms/worker_status", () => ({ useWorkerStatus: () => ({}), usePipelineStepWeights: () => [], COMMAND_LABELS: {} }));
jest.mock("@/components/time-frame-selector", () => () => null);
jest.mock("@/components/profile-avatar", () => () => null);
jest.mock("next/navigation", () => ({ usePathname: () => "/" }));

const { InstallationMark } = require("./navbar") as typeof import("./navbar");

function mark(country: { name: string; iso_2: string } | null, name: string): string {
  mockCountry.current = country;
  mockConfig.deploymentSlotName = name;
  return renderToStaticMarkup(
    <Provider store={createStore()}>
      <InstallationMark />
    </Provider>
  );
}

test("an installation in Mozambique shows its flag, StatBus's superscript and its name, leading home", () => {
  const html = mark({ name: "Mozambique", iso_2: "MZ" }, "Mozambique");
  const link = html.match(/<a [^>]*data-installation-logo=""[^>]*>/)?.[0] ?? "";
  expect(link).toContain('href="/"');
  expect(html).toContain('src="/flags/mz.svg"');
  expect(html).toContain('alt="Mozambique"');
  expect(html).toContain("data-installation-superscript");
  expect(html.replace(/<[^>]+>/g, "")).toBe("Mozambique");
});

test("Northern Cyprus's made-up code KK shows its own flag", () => {
  expect(mark({ name: "Turkish Republic of Northern Cyprus", iso_2: "KK" }, "Northern Cyprus")).toContain('src="/flags/kk.svg"');
});

test("with no country the name stands alone, with no flag", () => {
  const html = mark(null, "Development");
  expect(html).not.toContain("/flags/");
  expect(html.replace(/<[^>]+>/g, "")).toBe("Development");
});
