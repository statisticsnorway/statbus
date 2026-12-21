"use client";

import React, { useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { usePendingJobsByMode } from "@/atoms/import";
import { ImportJobCreator } from "../components/import-job-creator";
import { ImportTimeFrameSelector } from "../components/time-frame-selector";
import { Spinner } from "@/components/ui/spinner";
import { getBrowserRestClient } from "@/context/RestClientStore";
import {
  Accordion,
  AccordionContent,
  AccordionItem,
  AccordionTrigger,
} from "@/components/ui/accordion";
import { InfoBox } from "@/components/info-box";
import { PendingJobsList } from "../components/pending-jobs-list";
import { ImportDemoFiles } from "../components/import-demo-files";
import { statbusConfig } from '@/lib/statbus-config';

export default function UnitUpdatesPage() {
  const { jobs: pendingJobs, loading: isLoading, error, refreshJobs } = usePendingJobsByMode("generic_unit");
  const [isClient, setIsClient] = useState(false);
  const [hasLoadedOnce, setHasLoadedOnce] = useState(false);

  useGuardedEffect(() => {
    setIsClient(true);
  }, [], 'UploadUnitUpdatesPage:setClient');

  useGuardedEffect(() => {
    if (!isLoading) {
      setHasLoadedOnce(true);
    }
  }, [isLoading], 'UploadUnitUpdatesPage:setHasLoadedOnce');

  // Listen for any job updates and refresh the pending list
  useGuardedEffect(() => {
    // We connect after the initial load. If there are jobs, we listen for
    // updates to them. We always listen for new INSERTs.
    if (isLoading) return;

    const jobIds = pendingJobs.map(job => job.id).join(',');
    const eventSource = new EventSource(`/api/sse/import-jobs?ids=${jobIds}&scope=updates_and_all_inserts`);


    eventSource.onmessage = (event) => {
      try {
        if (!event.data) return;
        const ssePayload = JSON.parse(event.data);
        if (ssePayload.type === "connection_established" || ssePayload.type === "heartbeat") return;

        // Any other message implies a potential change in job status
        if (statbusConfig.debug) {
          console.log('SSE: Received job update, refreshing pending jobs for generic_unit.');
        }
        refreshJobs();
      } catch (e) {
        console.error("Failed to parse SSE message on pending jobs page:", e);
      }
    };

    eventSource.onerror = (error) => {
      console.error('SSE error on pending jobs page:', error);
      eventSource.close();
    };

    return () => {
      eventSource.close();
    };
  }, [refreshJobs, isLoading, pendingJobs], 'UploadUnitUpdatesPage:sseConnector');

  // The useGuardedEffect in usePendingJobsByPattern handles initial fetch.
  // If a manual refresh on mount is still desired for some reason, it can be added here,
  // but typically the hook's internal logic should suffice.
  // useGuardedEffect(() => {
  //   refreshJobs();
  // }, [refreshJobs]); // This might cause a double fetch if the hook also fetches.

  const handleDeleteJob = async (jobId: number) => {
    try {
      const client = await getBrowserRestClient();
      const { error } = await client.from("import_job").delete().eq("id", jobId);
      if (error) {
        throw error;
      }
      refreshJobs(); // Refresh the list after deletion
    } catch (err: unknown) {
      console.error("Failed to delete import job:", err);
      alert(`Error deleting job: ${err instanceof Error ? err.message : String(err)}`);
    }
  };

  if (isLoading && !hasLoadedOnce) {
    return <Spinner message="Checking for existing import jobs..." />;
  }

  if (error) {
    return <InfoBox variant="error"><p>Error loading pending jobs: {error}</p></InfoBox>;
  }

  return (
    <section className="space-y-8">
      <h1 className="text-center text-2xl">Update Units</h1>
      <p>
        Update the location, contact and statistics of legal units and
        establishments that exist. Each row finds its unit by identifier, legal
        unit or establishment, and changes only the columns the file gives.
      </p>

      {!isLoading && pendingJobs.length > 0 && (
        <PendingJobsList
          jobs={pendingJobs}
          onDeleteJob={handleDeleteJob}
          unitTypeTitle="Unit Updates"
          unitTypeDescription="unit update"
          uploadPathPrefix="/import/unit-updates/upload"
        />
      )}

      <ImportTimeFrameSelector unitType="unit-updates" />
      
      <ImportJobCreator 
        importMode="generic_unit"
        uploadPath="/import/unit-updates/upload"
        unitType="Unit Updates"
        onJobCreated={refreshJobs}
      />

      <Accordion type="single" collapsible>
        <AccordionItem value="Unit Update">
          <AccordionTrigger>What does a Unit Update do?</AccordionTrigger>
          <AccordionContent>
            <p className="mb-3">
              A Unit Update changes units the register already holds. Each row
              names a unit by one of its identifiers. The row updates that unit,
              a legal unit or an establishment, and a row whose identifier finds
              no unit is refused with the reason. Only the columns in the file
              change: physical and postal location with coordinates, contact,
              data source and statistical variables. Empty cells change nothing.
            </p>
          </AccordionContent>
        </AccordionItem>
        <AccordionItem value="Unit Updates File">
          <AccordionTrigger>What is a Unit Update file?</AccordionTrigger>
          <AccordionContent>
            <p className="mb-3">
              A Unit Update file is a CSV file with an identifier column and the
              columns to change. Download an example to see the structure. The
              correct example to use depends on the &quot;Time frame&quot;
              chosen above.
            </p>
            <ImportDemoFiles demoFile="unit_updates_demo.csv" sourceDatesDemoFile="unit_updates_with_source_dates_demo.csv" />
          </AccordionContent>
        </AccordionItem>
      </Accordion>
    </section>
  );
}
