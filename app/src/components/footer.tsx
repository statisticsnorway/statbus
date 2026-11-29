"use client";

import Link from "next/link";
import { Github, Globe } from "lucide-react";
import { CommandPaletteTriggerButton } from "@/components/command-palette/command-palette-trigger-button";
import { useAtomValue, useSetAtom } from "jotai";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { isAuthenticatedStrictAtom } from "@/atoms/auth";
import {
  artifactSHAAtom,
  refreshRunningIdentityAtom,
  runningIdentityAtom,
} from "@/atoms/running-identity";
import {
  runningVersionDisplay,
  runningVersionLabel,
} from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";
import { installationCountryAtom } from "@/atoms/getting-started";
import { CountryFlag } from "@/components/country-flag";
import Image from "next/image";
import logo from "@/../public/statbus-logo.png";
import { pendingUpgradeStatusAtom } from "@/atoms/upgrade-status";
import { UpgradeButton } from "@/components/navbar";

export function FooterSkeleton() {
  return (
    <footer className="border-t-2 border-gray-100 bg-ssb-dark">
      <div className="mx-auto max-w-(--breakpoint-xl) p-6 lg:py-12 lg:px-24">
        <div className="flex items-center justify-between space-x-2"></div>
      </div>
    </footer>
  );
}

import { useState } from "react";

export default function Footer() {
  const [mounted, setMounted] = useState(false);
  // Use derived isAuthenticatedAtom which handles loading state internally
  const isAuthenticated = useAtomValue(isAuthenticatedStrictAtom);
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const refreshRunningIdentity = useSetAtom(refreshRunningIdentityAtom);
  // Which installation this is, at a glance among many open tabs (p9xte6, owner 2026-11-23): the
  // configured country's flag and the deployment slot's name, quietly in the footer.
  const country = useAtomValue(installationCountryAtom);
  const installationName = statbusConfig.deploymentSlotName;
  const upgradeStatus = useAtomValue(pendingUpgradeStatusAtom);
  void country;
  void installationName;

  useGuardedEffect(
    () => {
      setMounted(true);
    },
    [],
    "Footer:setMounted"
  );

  useGuardedEffect(
    () => {
      void refreshRunningIdentity();
      const refreshInterval = window.setInterval(() => {
        void refreshRunningIdentity();
      }, 30000);
      window.addEventListener("focus", refresh);
      function refresh() {
        void refreshRunningIdentity();
      }
      return () => {
        window.clearInterval(refreshInterval);
        window.removeEventListener("focus", refresh);
      };
    },
    [refreshRunningIdentity],
    "Footer:refreshRunningIdentity"
  );

  // Determine justification based on mounted state and authentication
  // isAuthenticated is false if loading or not authenticated
  const showAuthenticatedLayout = mounted && isAuthenticated;
  const justificationClass = showAuthenticatedLayout
    ? "justify-between"
    : "justify-center";
  const version = runningVersionDisplay(
    runningIdentity,
    artifactSHA,
    statbusConfig.fallbackVersion,
    statbusConfig.fallbackCommit
  );
  const buildDetails =
    runningIdentity?.build_name &&
    runningIdentity.build_name !== runningIdentity.resolved_name
      ? `Registered as ${runningIdentity.build_name}`
      : undefined;

  return (
    <footer className="border-t-2 border-gray-100 bg-ssb-dark">
      <div className="mx-auto max-w-(--breakpoint-xl) p-6 lg:py-12 lg:px-24">
        <div className={`flex items-center space-x-2 ${justificationClass}`}>
          <div className="flex items-center justify-between space-x-3">
            {/* StatBus itself, at the foot (owner 2026-11-29 14:25-14:32, p9xte6, playing): its logo at
                its own size, back to the start page as the flag at the top is, then its version and
                an Upgrade notice beside the version it would replace, then the links. */}
            <Link href="/" title="StatBus Home" className="shrink-0">
              <Image src={logo} alt="Statbus Logo" className="h-9 w-9" />
            </Link>
            <span className="text-xs text-gray-300" title={buildDetails}>
              Statbus version{" "}
              <Link
                href={version.href}
                className="hover:text-ssb-neon underline"
              >
                {runningVersionLabel(version)}
              </Link>
              {version.name && version.commit && (
                <>
                  {" ("}
                  <Link
                    href={`https://github.com/statisticsnorway/statbus/commit/${artifactSHA}`}
                    className="hover:text-ssb-neon underline"
                  >
                    {version.commit}
                  </Link>
                  {")"}
                </>
              )}
            </span>
            {upgradeStatus && <UpgradeButton status={upgradeStatus} />}
            <Link
              href="https://github.com/statisticsnorway/statbus/"
              aria-label="Github Repository"
            >
              <Github size={22} className="stroke-ssb-neon" />
            </Link>
            <Link href="https://www.statbus.org" aria-label="Statbus homepage">
              <Globe size={22} className="stroke-ssb-neon" />
            </Link>
          </div>
          {/* Only render CommandPaletteTriggerButton if mounted, not loading, and authenticated */}
          {showAuthenticatedLayout && (
            <CommandPaletteTriggerButton className="text-white bg-transparent max-lg:hidden" />
          )}
        </div>
      </div>
    </footer>
  );
}
