import { atom, type Atom, type WritableAtom } from "jotai";
import { atomWithStorage, createJSONStorage, RESET } from "jotai/utils";
import type { TimeFrame } from "./time-frame";

/** The sessionStorage key holding the ident of the time frame this tab shows. */
export const TIME_FRAME_IDENT_KEY = "timeFrameIdent";

/** A day in the browser's own calendar, as "YYYY-MM-DD". */
export function localDay(date: Date = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/**
 * Whether a tab's list of frames is out of date for the frame it shows (owner 2026-11-29 22:49):
 * the list was read on an earlier day than today, and the frame moves with the day, the live frame
 * (valid_on is today) and the relative ones (the previous year moves on 1 January). A fixed frame
 * never moves, so its tab never needs the list again. The days compare as "YYYY-MM-DD" text.
 */
export function framesAreStale(shown: TimeFrame | null, readOn: string | null, today: string): boolean {
  if (!shown || !readOn) return false;
  return shown.kind !== "fixed" && readOn < today;
}

type SetFrame = TimeFrame | null | typeof RESET;

/**
 * The time frame a browser tab shows, as two atoms.
 *
 * `identAtom` is the ident of the frame chosen in this tab, kept in the tab's own
 * storage (sessionStorage in the app): it survives a reload of the tab and is never
 * read by another tab, so two tabs can show two years side by side and no tab can
 * overwrite another's choice. Nothing stored (a new tab) means the default frame.
 *
 * `selectedAtom` is the frame itself, read from this tab's own list of frames
 * (public.time_frame): the entry with the stored ident, else the default frame, the
 * live frame. Its period and valid_on therefore always come from the tab's list, so
 * when the list is fetched again (the day moves on) the selection follows without any
 * write. Setting it stores only the frame's ident; null or RESET returns to the
 * default frame.
 */
export function createTabTimeFrameAtoms(
  getStorage: () => Storage,
  timeFramesAtom: Atom<readonly TimeFrame[]>,
  defaultTimeFrameAtom: Atom<TimeFrame | null>
): {
  identAtom: WritableAtom<string | null, [string | null | typeof RESET], void>;
  selectedAtom: WritableAtom<TimeFrame | null, [SetFrame], void>;
} {
  const identAtom = atomWithStorage<string | null>(
    TIME_FRAME_IDENT_KEY,
    null,
    createJSONStorage<string | null>(getStorage)
  );
  const selectedAtom = atom(
    (get) => {
      const ident = get(identAtom);
      const chosen = ident ? get(timeFramesAtom).find((tf) => tf.ident === ident) : undefined;
      return chosen ?? get(defaultTimeFrameAtom);
    },
    (_get, set, frame: SetFrame) => {
      set(identAtom, frame === RESET || frame === null ? RESET : frame.ident);
    }
  );
  return { identAtom, selectedAtom };
}
