"use client";

// About (4tab5b, owner 2026-11-29 14:32-14:42): what is true of this installation, read live so it
// is never out of date, then the guides for its users and its operators, then StatBus's own
// pages: statbus.org first, the source code last. The footer's StatBus logo leads here.
import Link from "next/link";
import Image from "next/image";
import useSWR from "swr";
import { useAtomValue } from "jotai";
import { BookOpen, Code2, ExternalLink, Globe, Wrench } from "lucide-react";
import logo from "@/../public/statbus-logo.png";
import { useBaseData } from "@/atoms/base-data";
import { installationCountryAtom, settingsAtomAsync } from "@/atoms/getting-started";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import { restClientAtom } from "@/atoms/rest-client";
import { CountryFlag } from "@/components/country-flag";
import { runningVersionDisplay, runningVersionLabel } from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";
import { ABOUT_GUIDES, ABOUT_LINKS, type AboutGuide } from "./about-content";

/** One fact of the installation: a label and its value, the value "–" while unknown. */
function Fact({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="grid grid-cols-[12rem_1fr] gap-3 border-b border-gray-100 py-1.5 last:border-b-0" data-about-fact={label}>
      <dt className="text-gray-500">{label}</dt>
      <dd className="text-gray-900">{children ?? "–"}</dd>
    </div>
  );
}

function GuideList({ guides }: { guides: readonly AboutGuide[] }) {
  if (guides.length === 0) return <p className="text-sm text-gray-500">The guides for this section are being chosen.</p>;
  return (
    <ul className="space-y-2">
      {guides.map((g) => (
        <li key={g.href}>
          <a href={g.href} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 font-medium text-gray-900 underline-offset-2 hover:underline">
            {g.title}
            <ExternalLink className="h-3.5 w-3.5 text-gray-400" />
          </a>
          <p className="text-sm text-gray-600">{g.summary}</p>
        </li>
      ))}
    </ul>
  );
}

function Section({ icon: Icon, title, children, id }: { icon: typeof Globe; title: string; children: React.ReactNode; id: string }) {
  return (
    <section className="space-y-3" data-about-section={id}>
      <h2 className="flex items-center gap-2 text-lg font-semibold text-gray-900">
        <Icon className="h-5 w-5 text-gray-500" />
        {title}
      </h2>
      {children}
    </section>
  );
}

export default function AboutPage() {
  const country = useAtomValue(installationCountryAtom);
  const settings = useAtomValue(settingsAtomAsync);
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const client = useAtomValue(restClientAtom);
  const { statDefinitions, timeFrames } = useBaseData();
  const version = runningVersionDisplay(runningIdentity, artifactSHA, statbusConfig.fallbackVersion, statbusConfig.fallbackCommit);
  const { data: dataSources } = useSWR(client ? ["about:data-sources"] : null, async () => {
    const { data, error } = await client!.from("data_source_used").select("code,name").order("code");
    if (error) throw error;
    return data ?? [];
  });

  return (
    <main className="mx-auto w-full max-w-3xl space-y-10 px-4 py-10" data-about-page="">
      <header className="flex items-center gap-4">
        <span className="relative inline-block">
          <CountryFlag iso2={country?.iso_2} name={country?.name} className="h-auto w-14" />
        </span>
        <div>
          <h1 className="text-2xl font-semibold text-gray-900">
            About {statbusConfig.deploymentSlotName || "this StatBus"}
          </h1>
          <p className="text-gray-600">
            {country?.name ? `${country.name}'s statistical business register, ` : "A statistical business register, "}
            run on StatBus.
          </p>
        </div>
      </header>

      <Section icon={Globe} title="This installation" id="installation">
        <dl className="rounded border bg-white px-4 py-2 text-sm">
          <Fact label="Country">{country?.name}</Fact>
          <Fact label="Installation">{statbusConfig.deploymentSlotName}</Fact>
          <Fact label="StatBus version">
            <Link href={version.href} className="underline-offset-2 hover:underline">
              {runningVersionLabel(version)}
            </Link>
          </Fact>
          <Fact label="Activity standard">{settings?.activity_category_standard?.name}</Fact>
          <Fact label="Statistical variables">
            {statDefinitions.length > 0 ? statDefinitions.map((d) => d.name ?? d.code).join(", ") : null}
          </Fact>
          <Fact label="Data sources">
            {dataSources && dataSources.length > 0 ? dataSources.map((d) => d.name ?? d.code).join(", ") : dataSources ? "None in use yet" : null}
          </Fact>
          <Fact label="Time frames">
            {timeFrames.length > 0 ? timeFrames.map((t) => t.name ?? t.ident).join(", ") : null}
          </Fact>
        </dl>
      </Section>

      <Section icon={BookOpen} title="Using it" id="using">
        <GuideList guides={ABOUT_GUIDES.using} />
      </Section>

      <Section icon={Wrench} title="Operating it" id="operating">
        <GuideList guides={ABOUT_GUIDES.operating} />
      </Section>

      <Section icon={Code2} title="More about StatBus" id="more">
        <ul className="space-y-2">
          {ABOUT_LINKS.map((l) => (
            <li key={l.href} className="flex items-start gap-3">
              {l.kind === "home" ? (
                <Image src={logo} alt="" className="mt-0.5 h-5 w-5" />
              ) : (
                <Code2 className="mt-0.5 h-5 w-5 text-gray-500" />
              )}
              <div>
                <a href={l.href} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 font-medium text-gray-900 underline-offset-2 hover:underline">
                  {l.title}
                  <ExternalLink className="h-3.5 w-3.5 text-gray-400" />
                </a>
                <p className="text-sm text-gray-600">{l.summary}</p>
              </div>
            </li>
          ))}
        </ul>
      </Section>
    </main>
  );
}
