/**
 * tvmtk4: a job's failure message is written in lines (issue, consequence, remedies), and the box
 * the data page and the jobs list's error dialog show it in keeps those lines. Rendered statically
 * (node environment).
 */
import { renderToStaticMarkup } from "react-dom/server";
import { JobErrorDisplay } from "./ErrorDisplay";

const message =
  "1 date in birth_date is not a real day: row 1 has 2010-02-31.\nNothing was imported.\nCorrect it in your file and import again.";

describe("JobErrorDisplay", () => {
  it("shows a job's message with its line breaks kept", () => {
    const html = renderToStaticMarkup(<JobErrorDisplay error={JSON.stringify({ error: message })} />);
    const box = html.match(/<div class="([^"]*)" data-job-error-message="">([^<]*)<\/div>/);
    expect(box?.[1].split(" ")).toContain("whitespace-pre-line");
    expect(box?.[2].split("\n")).toEqual([
      "1 date in birth_date is not a real day: row 1 has 2010-02-31.",
      "Nothing was imported.",
      "Correct it in your file and import again.",
    ]);
  });
});
