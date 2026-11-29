"use client";

import Link from "next/link";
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
import ProfileAvatar from "@/components/profile-avatar";
import Image from "next/image";
import logo from "@/../public/statbus-logo.png";
import { pendingUpgradeStatusAtom, type UpgradeStatus } from "@/atoms/upgrade-status";
import { ArrowUpCircle } from "lucide-react";
import { cn } from "@/lib/utils";

/**
 * A pending software upgrade, beside the version it would replace (owner 2026-11-29 14:25, p9xte6):
 * blue when available, yellow when scheduled, pulsing while it runs; it opens the upgrades page.
 */
function UpgradeButton({ status }: { status: UpgradeStatus }) {
  return (
    <Link
      href="/admin/upgrades"
      className={cn(
        "flex items-center gap-1.5 rounded-md border-2 border-dashed px-2.5 py-1 text-xs font-medium transition-colors",
        status === "in_progress"
          ? "border-yellow-400 bg-yellow-400/15 text-yellow-300 animate-pulse"
          : status === "scheduled"
            ? "border-yellow-400 bg-yellow-400/10 text-yellow-300"
            : "border-blue-400 bg-blue-400/10 text-blue-300"
      )}
      title={`Software upgrade ${status}`}
    >
      <ArrowUpCircle className="h-3.5 w-3.5" />
      {status === "in_progress" ? "Upgrading..." : "Upgrade"}
    </Link>
  );
}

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
  const upgradeStatus = useAtomValue(pendingUpgradeStatusAtom);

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
            {/* StatBus itself, at the foot (owner 2026-11-29 14:25-14:42, p9xte6): its logo at its own
                size leads to About (4tab5b), where statbus.org, the guides and the source code are;
                then its version and an Upgrade notice beside the version it would replace. */}
            <Link href="/about" title="About StatBus" className="shrink-0" data-footer-about="">
              <Image src={logo} alt="About StatBus" className="h-9 w-9" />
            </Link>
            <span className="text-xs text-gray-300" title={buildDetails}>
              {/* The version and commit open on GitHub in a new tab, so StatBus stays open (owner
                  2026-11-29 18:26); so do all links that leave StatBus. */}
              Statbus version{" "}
              <Link
                href={version.href}
                target="_blank"
                rel="noreferrer"
                className="hover:text-ssb-neon underline"
                data-footer-version=""
              >
                {runningVersionLabel(version)}
              </Link>
              {version.name && version.commit && (
                <>
                  {" ("}
                  <Link
                    href={`https://github.com/statisticsnorway/statbus/commit/${artifactSHA}`}
                    target="_blank"
                    rel="noreferrer"
                    className="hover:text-ssb-neon underline"
                  >
                    {version.commit}
                  </Link>
                  {")"}
                </>
              )}
            </span>
            {upgradeStatus && <UpgradeButton status={upgradeStatus} />}
          </div>
          {/* The signed-in user, at the bottom right (owner 2026-11-29 15:02, p9xte6): the menu (☰)
              keeps the top right on every screen size; the profile is a rare destination, also
              reached from the menu. Its initial names who is signed in, its title the e-mail. */}
          {showAuthenticatedLayout && <ProfileAvatar className="h-9 w-9 text-ssb-dark" />}
        </div>
      </div>
    </footer>
  );
}
