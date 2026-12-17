import type { Enums } from "@/lib/database.types";

type DateFormat = Enums<"import_date_format">;

/** The date forms a file may use (public.import_date_format), in the order the upload page lists them. */
export const dateFormatChoices: DateFormat[] = ["YYYY-MM-DD", "DD.MM.YYYY", "DD/MM/YYYY", "MM/DD/YYYY"];

const words: Record<DateFormat, string> = {
  "YYYY-MM-DD": "year-month-day, like 2010-08-17",
  "DD.MM.YYYY": "day.month.year, like 17.08.2010",
  "DD/MM/YYYY": "day/month/year, like 17/08/2010",
  "MM/DD/YYYY": "month/day/year, like 08/17/2010",
};

/** A date form in plain words, with 17 August 2010 written in it. */
export function dateFormatLabel(format: DateFormat): string {
  return words[format];
}

/** The answers a job takes from its definition unless it states its own. */
interface JobAnswers {
  empty_cells: Enums<"import_empty_cells">;
  strategy: Enums<"import_strategy">;
  date_format: DateFormat;
}

/**
 * Whether the upload page opens in Advanced: when the job already answers otherwise than its
 * definition, so the person sees the answer that differs (empty cells, units, date format).
 */
export function startsInAdvanced(job: JobAnswers | null | undefined, definition: JobAnswers | null | undefined): boolean {
  if (!job || !definition) return false;
  return job.empty_cells !== definition.empty_cells
    || job.strategy !== definition.strategy
    || job.date_format !== definition.date_format;
}
