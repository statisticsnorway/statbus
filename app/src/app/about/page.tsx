"use client";

// About (4tab5b, owner 2026-11-29 16:49): one short page. A sentence of what StatBus is, with
// statbus.org and the source code linked in it, then the guides for the version running here,
// for using StatBus and for operating an installation. The version itself is in the footer; the
// footer's StatBus logo leads here.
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
      <header className="flex items-start gap-4">
        <Image src={logo} alt="" className="h-14 w-14 shrink-0" />
        <div className="space-y-2">
          <h1 className="text-2xl font-semibold text-gray-900">About StatBus</h1>
          <p className="text-gray-700">
            StatBus is a statistical business register: it keeps {country?.name ? `${country.name}'s` : "a country's"}{" "}
            enterprises, legal units and establishments, how they belong together and how they change over time.
            Statistics Norway makes it, and it is open source: read more at{" "}
            <a href="https://www.statbus.org" target="_blank" rel="noreferrer" className={outward} data-about-link="statbus.org">
              statbus.org
            </a>{" "}
            or see{" "}
            <a href="https://github.com/statisticsnorway/statbus" target="_blank" rel="noreferrer" className={outward} data-about-link="source">
              its source code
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
          Operating an installation
        </h2>
        <GuideList guides={OPERATOR_GUIDES} docsRef={docsRef} />
      </section>
    </main>
  );
}
