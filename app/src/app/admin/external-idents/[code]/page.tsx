"use client";
import Link from "next/link";
import { use } from "react";
import { useRouter } from "next/navigation";
import { useBaseData } from "@/atoms/base-data";
import AdminPageLayout from "../../page-layout";
import { ExternalIdentTypeForm } from "../external-idents-form";
import { useExternalIdentType } from "../use-external-ident-type";
import { useExemptionCount } from "./exemptions/use-exemptions";

/** An identifier type's page: its fields and rule, with a link to its exemptions. */
export default function ExternalIdentTypePage({
  params,
}: {
  readonly params: Promise<{ code: string }>;
}) {
  const { code } = use(params);
  const router = useRouter();
  const { refreshBaseData } = useBaseData();
  const { externalIdentType, isLoading } = useExternalIdentType(code);
  const exemptionCount = useExemptionCount(externalIdentType?.id ?? null);

  return (
    <AdminPageLayout
      title={externalIdentType?.name ?? code}
      subtitle={
        <span className="flex items-center justify-between gap-4">
          <span>The identifier type, its value rule and its exemptions.</span>
          {externalIdentType?.shape === "regular" && (
            <Link
              href={`/admin/external-idents/${encodeURIComponent(code)}/exemptions`}
              className="text-sm underline"
              data-testid="exemptions-link"
            >
              Exemptions
              {exemptionCount === null ? "" : ` (${exemptionCount})`}
            </Link>
          )}
        </span>
      }
      crumbs={[
        { href: "/admin/external-idents", label: "External Identifier Types" },
      ]}
    >
      {externalIdentType ? (
        <ExternalIdentTypeForm
          key={externalIdentType.id}
          externalIdentType={externalIdentType}
          onSuccess={() => {
            refreshBaseData();
            router.push("/admin/external-idents");
          }}
        />
      ) : (
        !isLoading && <p role="alert">No identifier type with code {code}.</p>
      )}
    </AdminPageLayout>
  );
}
