"use client";

import React, { useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useRouter } from "next/navigation";
import { useImportManager, ImportMode } from "@/atoms/import"; // Updated import
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { describeError } from "@/lib/error-format";
import type { Enums } from "@/lib/database.types";
import { useFixedFrameConfirmation } from "@/components/fixed-frame-confirmation";

interface ImportJobCreatorProps {
  importMode: ImportMode;
  uploadPath: string;
  unitType: string;
  onJobCreated?: () => void;
}

export function ImportJobCreator({ importMode, uploadPath, unitType, onJobCreated }: ImportJobCreatorProps) {
  const [isCreating, setIsCreating] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const {
    createImportJob,
    importState,
    loadDefinitions,
    timeFrame,
    setReview,
  } = useImportManager();
  const router = useRouter();

  // Load the definition for this import mode when the component mounts
  useGuardedEffect(() => {
    loadDefinitions(importMode);
  }, [loadDefinitions, importMode], 'ImportJobCreator:loadDefinitions');

  const { useExplicitDates, explicitStartDate, explicitEndDate, selectedDefinition } = importState;
  const { selectedTimeFrame } = timeFrame;
  const { ask, dialog } = useFixedFrameConfirmation();
  // x9v924: one press creates one job. isCreating disables the button only from the next render,
  // so two click events in the same tick both reached createJob and made two jobs; the ref is set
  // at once, and stays set until the page leaves or the create fails.
  const creatingRef = useRef(false);

  // A job on a relative or fixed frame, or with explicit dates in the past,
  // asks first (useFixedFrameConfirmation); a job with source dates carries
  // its dates in the file and is not asked about here.
  const handleContinue = () => {
    if (creatingRef.current) return;
    const period =
      selectedDefinition?.valid_time_from === 'job_provided'
        ? useExplicitDates
          ? { from: explicitStartDate, to: explicitEndDate }
          : { from: selectedTimeFrame?.valid_from, to: selectedTimeFrame?.valid_to }
        : { from: null, to: null };
    if (!ask(period.from, period.to, () => void createJob())) void createJob();
  };

  const createJob = async () => {
    if (selectedDefinition?.valid_time_from === 'job_provided') {
      if (useExplicitDates) {
        if (!explicitStartDate || !explicitEndDate) {
          setError("Please provide both a start and end date.");
          return;
        }
      } else if (!selectedTimeFrame) {
        setError("Please select a time frame.");
        return;
      }
    }

    if (creatingRef.current) return;
    creatingRef.current = true;
    setIsCreating(true);
    setError(null);

    try {
      const job = await createImportJob();
      if (job) {
        onJobCreated?.();
        // The start page's query (e.g. ?strategy=update_only from the command palette's
        // 'Update legal units') goes on to the upload page, which opens with that answer.
        router.push(`${uploadPath}/${job.slug}${window.location.search}`);
      } else {
        creatingRef.current = false;
        setError("Failed to create import job");
      }
    } catch (err) {
      creatingRef.current = false;
      setError(`Error creating import job: ${describeError(err)}`);
    } finally {
      setIsCreating(false);
    }
  };

  return (
    <div className="mt-6">
      {dialog}
      {error && (
        <div className="bg-red-50 border border-red-200 text-red-700 px-4 py-3 rounded mb-4">
          {error}
        </div>
      )}

      <div className="flex items-center space-x-2 mb-4">
        <label htmlFor="review-mode" className="text-sm">
          Review mode
        </label>
        <Select
          value={importState.review}
          onValueChange={(value) => setReview(value as Enums<"import_review_mode">)}
        >
          <SelectTrigger id="review-mode" className="w-48">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value="if_warnings_or_errors">Review if warnings or errors</SelectItem>
            <SelectItem value="if_errors">Review if errors</SelectItem>
            <SelectItem value="always">Always review</SelectItem>
            <SelectItem value="never">Never review</SelectItem>
          </SelectContent>
        </Select>
      </div>

      <Button
        onClick={handleContinue}
        disabled={isCreating || !selectedDefinition}
        className="w-full"
      >
        {isCreating ? <Spinner className="mr-2 h-4 w-4" /> : null}
        Continue to Upload {unitType}
      </Button>
    </div>
  );
}
