"use client";
import {
  updateLegalUnit,
  updateLocation,
} from "@/app/legal-units/[id]/update-legal-unit-server-actions";
import React, { useActionState } from "react";
import { z } from "zod";
import { generalInfoSchema } from "@/app/legal-units/[id]/general-info/validation";
import { FormField } from "@/components/form/form-field";
import { useBaseData } from "@/atoms/base-data";
import { updateExternalIdent } from "@/app/legal-units/[id]/update-external-ident-server-action";
import { Tables } from "@/lib/database.types";
import { EditableField } from "@/components/form/editable-field";
import { EditableHierarchicalField } from "@/components/form/editable-hierarchical-field";
import { SubmissionFeedbackDebugInfo } from "@/components/form/submission-feedback-debug-info";
import { useStatisticalUnitDetails } from "@/components/statistical-unit-details/use-unit-details";
import Loading from "@/components/statistical-unit-details/loading";
import UnitNotFound from "@/components/statistical-unit-details/unit-not-found";
import { EditableFieldWithMetadata } from "@/components/form/editable-field-with-metadata";
import { EditableFieldGroup } from "@/components/form/editable-field-group";
import { useUnitQualityMarks } from "@/components/statistical-unit-details/use-unit-quality-marks";
import { QualityMark } from "@/components/statistical-unit-details/quality-mark";
import { SelectFormField } from "@/components/form/select-form-field";
import { useDetailsPageData } from "@/atoms/edits";
import { countryOptions } from "@/components/form/country-options";
import { codeListOptions } from "@/components/form/code-list-options";
import { missingRegionNote, useMissingRegionCodes } from "@/app/regions/missing-region-codes";
import { useSWRConfig } from "swr";
import { EditableImageFieldWithMetadata } from "@/components/form/editable-image-field-with-metadata";
import { useClientReady } from "@/hooks/use-client-ready";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { LOCATION_COLUMNS } from "@/components/form/read-edit-range";
import { CoordinateRow } from "@/components/map/coordinate-row";

export default function GeneralInfoForm({ id }: { readonly id: string }) {
  const [state, formAction] = useActionState(
    updateLegalUnit.bind(null, id, "general-info"),
    null
  );
  const [externalIdentState, externalIdentFormAction] = useActionState(
    updateExternalIdent.bind(null, id, "legal_unit"),
    null
  );

  const [locationState, locationAction] = useActionState(
    updateLocation.bind(null, id, "legal_unit"),
    null
  );
  const { externalIdentTypes } = useBaseData();
  const { regions, countries, domesticCountryId } = useDetailsPageData();
  // The codes stored as no region (public.region_kind missing, 5necw2): not a choice, named under an empty Region.
  const noRegionNote = missingRegionNote(useMissingRegionCodes());

  const qualityMarks = useUnitQualityMarks(id, "legal_unit");
  const { data, isLoading, revalidate, error } = useStatisticalUnitDetails(
    id,
    "legal_unit"
  );

  const { mutate } = useSWRConfig();

  const isClient = useClientReady();

  useGuardedEffect(
    () => {
      if (
        externalIdentState?.status === "success" ||
        state?.status === "success" ||
        locationState?.status === "success"
      ) {
        // Keys hold the unit's id as a number (the notes box: ["unit-notes", column, id]) or as the page's string.
        mutate((key) => Array.isArray(key) && key.some((part) => String(part) === id));
      }
    },
    [externalIdentState, state, locationState, mutate, id],
    "GeneralInfoForm:revalidateAfterUpdate"
  );
  if (!isClient) {
    return <Loading />;
  }
  if (!isLoading && !data) {
    return <UnitNotFound />;
  }
  const legalUnit = data?.legal_unit?.[0];

  const physicalLocation = legalUnit?.location?.find(
    (loc) => loc.type === "physical"
  );

  const regionOptions = codeListOptions(
    regions.filter((region) => region.kind !== "missing"),
    { optional: true, noneLabel: "No region" }
  );
  const countriesOptions = countryOptions(countries, domesticCountryId);

  return (
    <div className="space-y-2">
      <EditableFieldWithMetadata
        fieldId="name"
        label="Name"
        value={legalUnit?.name || ""}
        response={state}
        formAction={formAction}
        metadata={legalUnit}
        editSource={{ table: "legal_unit", match: { id: parseInt(id, 10) }, column: "name" }}
      />
      <EditableImageFieldWithMetadata
        fieldId="image"
        label="Image"
        imageId={legalUnit?.image_id}
        unitType="legal_unit"
        formAction={formAction}
        response={state}
        metadata={legalUnit}
      />
      <div className="grid lg:grid-cols-2 gap-4 p-2">
        {externalIdentTypes.map(
          (type: Tables<"external_ident_type_enabled">) => {
            const value = legalUnit?.external_idents[type.code];

            // Use hierarchical field component for hierarchical identifier types
            if (type.shape === "hierarchical" && type.labels) {
              return (
                <EditableHierarchicalField
                  key={type.code}
                  fieldId={`${type.code}`}
                  label={type.name ?? type.code!}
                  value={value}
                  identType={type}
                  response={externalIdentState}
                  formAction={externalIdentFormAction}
                />
              );
            }

            return (
              <EditableField
                key={type.code}
                identCode={type.code}
                fieldId={`${type.code}`}
                label={type.name ?? type.code!}
                value={value}
                response={externalIdentState}
                formAction={externalIdentFormAction}
              />
            );
          }
        )}
      </div>
      <SubmissionFeedbackDebugInfo state={externalIdentState} />
      <EditableFieldGroup
        key={physicalLocation?.id}
        fieldGroupId="physical-location"
        qualityMark={<QualityMark findings={qualityMarks.get("physical_location")} />}
        title="Physical Location"
        action={locationAction}
        response={locationState}
        metadata={physicalLocation}
        hiddenFields={{ type: "physical" }}
        editSource={{
          table: "location",
          match: { legal_unit_id: parseInt(id, 10), type: "physical" },
          column: [...LOCATION_COLUMNS],
        }}
        shownValues={physicalLocation ?? undefined}
      >
        {({ isEditing, valueOf }) => (
          <div className="flex flex-col gap-4">
            <div className="grid lg:grid-cols-3 gap-4">
              <FormField
                name="address_part1"
                label="Address Part 1"
                value={valueOf("address_part1", physicalLocation?.address_part1)}
                response={locationState}
                readonly={!isEditing}
              />
              <FormField
                name="address_part2"
                label="Address Part 2"
                value={valueOf("address_part2", physicalLocation?.address_part2)}
                response={locationState}
                readonly={!isEditing}
              />
              <FormField
                name="address_part3"
                label="Address Part 3"
                value={valueOf("address_part3", physicalLocation?.address_part3)}
                response={locationState}
                readonly={!isEditing}
              />
            </div>

            <div className="grid lg:grid-cols-2 gap-4">
              <FormField
                name="postcode"
                label="Post Code"
                value={valueOf("postcode", physicalLocation?.postcode)}
                response={null}
                readonly={!isEditing}
              />
              <FormField
                name="postplace"
                label="Post Place"
                value={valueOf("postplace", physicalLocation?.postplace)}
                response={null}
                readonly={!isEditing}
              />
              <SelectFormField
                name="region_id"
                label="Region"
                readonly={!isEditing}
                value={valueOf("region_id", physicalLocation?.region?.id)}
                options={regionOptions}
                placeholder="Select a region"
                noteWhenEmpty={noRegionNote}
              />
              <SelectFormField
                name="country_id"
                label="Country"
                value={valueOf("country_id", physicalLocation?.country?.id)}
                options={countriesOptions}
                readonly={!isEditing}
                placeholder="Select a country"
              />
            </div>
            <CoordinateRow
              isEditing={isEditing}
              stored={{
                latitude: valueOf("latitude", physicalLocation?.latitude),
                longitude: valueOf("longitude", physicalLocation?.longitude),
                altitude: valueOf("altitude", physicalLocation?.altitude),
              }}
              regions={regions}
              countries={countries}
              regionId={valueOf("region_id", physicalLocation?.region?.id)}
            />
          </div>
        )}
      </EditableFieldGroup>
    </div>
  );
}
