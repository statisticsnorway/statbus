"use client";

// About (4tab5b, owner 2026-11-29 16:49-16:53): one short page. What StatBus is, a statistical
// business register as the canonical works describe one, the UN Guidelines on Statistical Business
// Registers and Eurostat's Business Registers Recommendations Manual (both cited by
// doc/METHODOLOGICAL_GUIDELINE.md), what this installation keeps, and statbus.org and the source
// code linked in the text; then the guides for the version running here. The version itself is in
// the footer; the footer's StatBus logo leads here.
import Image from "next/image";
import { useAtomValue } from "jotai";
import { BookOpen, ExternalLink, Wrench } from "lucide-react";
import logo from "@/../public/statbus-logo.png";
import { installationCountryAtom } from "@/atoms/getting-started";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import { docAtVersion, runningDocsRef } from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";
import { OPERATOR_GUIDES, USER_GUIDES, type Guide } from "./guides";

const outward = "font-medium text-gray-900 underline underline-offset-2 hover:text-gray-600";

function GuideList({ guides, docsRef }: { guides: readonly Guide[]; docsRef: string }) {
  return (
    <ol className="space-y-3">
      {guides.map((g) => (
        <li key={g.path} data-guide={g.path}>
          <a href={docAtVersion(docsRef, g.path)} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 font-medium text-gray-900 underline-offset-2 hover:underline">
            {g.title}
            <ExternalLink className="h-3.5 w-3.5 text-gray-400" />
          </a>
          <p className="text-sm text-gray-600">{g.summary}</p>
        </li>
      ))}
    </ol>
  );
}

export default function AboutPage() {
  const country = useAtomValue(installationCountryAtom);
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const docsRef = runningDocsRef(runningIdentity, artifactSHA, statbusConfig.fallbackVersion, statbusConfig.fallbackCommit);

  return (
    <main className="mx-auto w-full max-w-3xl space-y-10 px-4 py-10" data-about-page="">
      {/* Formatted as the sections below (owner 2026-11-29 23:23): the logo beside the heading as
          their icons are, and the text at the page's one left margin. */}
      <header className="space-y-3">
        <h1 className="flex items-center gap-3 text-2xl font-semibold text-gray-900">
          <Image src={logo} alt="" className="h-9 w-9 shrink-0" />
          About StatBus
        </h1>
        <div>
          <p className="text-gray-700">
            StatBus is a statistical business register, as described by the{" "}
            <a
              href="https://unstats.un.org/unsd/business-stat/SBR/Documents/UN_Guidelines_on_SBR.pdf"
              target="_blank"
              rel="noreferrer"
              className={outward}
              data-about-link="un-sbr-guidelines"
              title="United Nations, Guidelines on Statistical Business Registers"
            >
              United Nations&rsquo; guidelines
            </a>{" "}
            and{" "}
            <a
              href="https://ec.europa.eu/eurostat/web/products-manuals-and-guidelines/-/ks-32-10-216"
              target="_blank"
              rel="noreferrer"
              className={outward}
              data-about-link="eurostat-br-manual"
              title="Eurostat, Business Registers Recommendations Manual"
            >
              Eurostat&rsquo;s recommendations
            </a>
            . This installation keeps{" "}
            <strong className="font-semibold text-gray-900" data-about-country="">
              {country?.name ? `${country.name}’s` : "the country’s"}
            </strong>{" "}
            enterprises, legal units and establishments, how they belong together and how they change over time.
            StatBus is made by Statistics Norway and is open source: read more at{" "}
            <a href="https://www.statbus.org" target="_blank" rel="noreferrer" className={outward} data-about-link="statbus.org">
              statbus.org
            </a>
            ; the source code is available from{" "}
            <a href="https://github.com/statisticsnorway/statbus" target="_blank" rel="noreferrer" className={outward} data-about-link="source">
              GitHub
            </a>
            .
          </p>
        </div>
      </header>

      <section className="space-y-3" data-documentation-section="using">
        <h2 className="flex items-center gap-2 text-lg font-semibold text-gray-900">
          <BookOpen className="h-5 w-5 text-gray-500" />
          Using StatBus
        </h2>
        <GuideList guides={USER_GUIDES} docsRef={docsRef} />
      </section>

      <section className="space-y-3" data-documentation-section="operating">
        <h2 className="flex items-center gap-2 text-lg font-semibold text-gray-900">
          <Wrench className="h-5 w-5 text-gray-500" />
          Operating StatBus
        </h2>
        <GuideList guides={OPERATOR_GUIDES} docsRef={docsRef} />
      </section>
    </main>
  );
}
