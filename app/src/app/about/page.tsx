"use client";

// About (4tab5b, owner 2026-11-29 15:02): StatBus itself, the system this installation runs: what
// it is, the version running here, where to read more (the guides, statbus.org), its source and
// licence. Facts of the installation's own data (activity standard, variables, data sources) live
// on the dashboard and in getting started; the guides on the Documentation page. The footer's
// StatBus logo leads here.
import Link from "next/link";
import Image from "next/image";
import { useAtomValue } from "jotai";
import { BookOpen, Code2, ExternalLink, Scale } from "lucide-react";
import logo from "@/../public/statbus-logo.png";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import { runningVersionDisplay, runningVersionLabel } from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";

/** One place to read more: a title that opens it, and a line saying what is there. */
function Place({ icon, title, summary, href, external }: { icon: React.ReactNode; title: string; summary: string; href: string; external?: boolean }) {
  return (
    <li className="flex items-start gap-3" data-about-link={href}>
      <span className="mt-0.5 shrink-0">{icon}</span>
      <div>
        {external ? (
          <a href={href} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 font-medium text-gray-900 underline-offset-2 hover:underline">
            {title}
            <ExternalLink className="h-3.5 w-3.5 text-gray-400" />
          </a>
        ) : (
          <Link href={href} className="font-medium text-gray-900 underline-offset-2 hover:underline">
            {title}
          </Link>
        )}
        <p className="text-sm text-gray-600">{summary}</p>
      </div>
    </li>
  );
}

export default function AboutPage() {
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const version = runningVersionDisplay(runningIdentity, artifactSHA, statbusConfig.fallbackVersion, statbusConfig.fallbackCommit);

  return (
    <main className="mx-auto w-full max-w-3xl space-y-10 px-4 py-10" data-about-page="">
      <header className="flex items-center gap-4">
        <Image src={logo} alt="" className="h-14 w-14" />
        <div>
          <h1 className="text-2xl font-semibold text-gray-900">About StatBus</h1>
          <p className="text-gray-600">
            A statistical business register for national statistics offices, made by Statistics Norway and open
            source.
          </p>
        </div>
      </header>

      <dl className="rounded border bg-white px-4 py-2 text-sm">
        <div className="grid grid-cols-[12rem_1fr] gap-3 py-1.5" data-about-fact="version">
          <dt className="text-gray-500">Version running here</dt>
          <dd className="text-gray-900">
            <a href={version.href} target="_blank" rel="noreferrer" className="underline-offset-2 hover:underline">
              {runningVersionLabel(version)}
            </a>
          </dd>
        </div>
      </dl>

      <ul className="space-y-4">
        <Place
          icon={<BookOpen className="h-5 w-5 text-gray-500" />}
          title="Documentation"
          summary="Guides for using StatBus and for operating an installation, for the version running here."
          href="/documentation"
        />
        <Place
          icon={<Image src={logo} alt="" className="h-5 w-5" />}
          title="statbus.org"
          summary="What StatBus is, who uses it, and news of the project."
          href="https://www.statbus.org"
          external
        />
        <Place
          icon={<Scale className="h-5 w-5 text-gray-500" />}
          title="Licence: Apache 2.0"
          summary="Free to use, change and share, under the Apache License, Version 2.0. Copyright Statistics Norway."
          href="https://github.com/statisticsnorway/statbus/blob/master/LICENSE"
          external
        />
        <Place
          icon={<Code2 className="h-5 w-5 text-gray-500" />}
          title="Source code on GitHub"
          summary="Its code, its releases and its issue tracker."
          href="https://github.com/statisticsnorway/statbus"
          external
        />
      </ul>
    </main>
  );
}
