import { csvHeaderNames, quotedIdentifier } from "@/lib/csv-header";

describe("csvHeaderNames", () => {
  test("reads plain and quoted names alike, as R's write.csv writes them", () => {
    expect(csvHeaderNames("tax_ident,name,birth_date")).toEqual(["tax_ident", "name", "birth_date"]);
    expect(csvHeaderNames('"tax_ident","name","birth_date"')).toEqual(["tax_ident", "name", "birth_date"]);
  });

  test("keeps a comma or a doubled quote inside a quoted name", () => {
    expect(csvHeaderNames('"a,b","say ""hi""",c')).toEqual(["a,b", 'say "hi"', "c"]);
  });

  test("drops a byte-order mark, surrounding spaces and a carriage return", () => {
    expect(csvHeaderNames('\uFEFF"tax_ident", name ,"birth_date"\r')).toEqual(["tax_ident", "name", "birth_date"]);
  });
});

describe("quotedIdentifier", () => {
  test("quotes a name for COPY's column list, doubling inner quotes", () => {
    expect(quotedIdentifier("tax_ident")).toBe('"tax_ident"');
    expect(quotedIdentifier('say "hi"')).toBe('"say ""hi"""');
  });
});
