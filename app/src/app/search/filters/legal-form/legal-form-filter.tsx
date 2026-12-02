"use client";
import LegalFormOptions from "@/app/search/filters/legal-form/legal-form-options";
import { useSearchPageData } from "@/atoms/search";
import { legalFormFilterOptions } from "@/app/search/filters/filter-options";

export default function LegalFormFilter() {
  const { allLegalForms } = useSearchPageData();

  return (
    <LegalFormOptions
      options={legalFormFilterOptions(allLegalForms ?? [])}
    />
  );
}
