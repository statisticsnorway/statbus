"use client";
import { useRouter } from "next/navigation";
import { useBaseData } from "@/atoms/base-data";
import AdminPageLayout from "../../page-layout";
import { ExternalIdentTypeForm } from "../external-idents-form";

export default function NewExternalIdentTypePage() {
  const router = useRouter();
  const { refreshBaseData } = useBaseData();
  return (
    <AdminPageLayout
      title="New"
      subtitle="A new identifier type; its rule is set on its page once created."
      crumbs={[
        { href: "/admin/external-idents", label: "External Identifier Types" },
      ]}
    >
      <ExternalIdentTypeForm
        externalIdentType={null}
        onSuccess={() => {
          refreshBaseData();
          router.push("/admin/external-idents");
        }}
      />
    </AdminPageLayout>
  );
}
