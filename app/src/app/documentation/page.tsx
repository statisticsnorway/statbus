"use client";

// Documentation (4tab5b, owner 2026-11-29 15:02): the guides for this installation's version, for
// the people using it and the people operating it, each opening the document as it reads in that
// version. About (/about) is StatBus itself; this page is how to work with it.
import { useAtomValue } from "jotai";
import { BookOpen, ExternalLink, Wrench } from "lucide-react";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import { docAtVersion, runningDocsRef, runningVersionDisplay, runningVersionLabel } from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";
import { OPERATOR_GUIDES, USER_GUIDES, type Guide } from "./guides";

function GuideList({ guides, docsRef }: { guides: readonly Guide[]; docsRef: string }) {
  return (
    <ol className="space-y-3">
      {guides.map((g) => (
        <li key={g.path} data-guide={g.path}>
          <a
            href={docAtVersion(docsRef, g.path)}
            target="_blank"
            rel="noreferrer"
            className="inline-flex items-center gap-1 font-medium text-gray-900 underline-offset-2 hover:underline"
          >
            {g.title}
            <ExternalLink className="h-3.5 w-3.5 text-gray-400" />
          </a>
          <p className="text-sm text-gray-600">{g.summary}</p>
        </li>
      ))}
    </ol>
  );
}

export default function DocumentationPage() {
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const args = [runningIdentity, artifactSHA, statbusConfig.fallbackVersion, statbusConfig.fallbackCommit] as const;
  const docsRef = runningDocsRef(...args);
  const versionLabel = runningVersionLabel(runningVersionDisplay(...args));

  return (
    <main className="mx-auto w-full max-w-3xl space-y-10 px-4 py-10" data-documentation-page="">
      <header>
        <h1 className="text-2xl font-semibold text-gray-900">Documentation</h1>
        <p className="text-gray-600">The guides for StatBus {versionLabel}, the version this installation runs, in reading order.</p>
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
