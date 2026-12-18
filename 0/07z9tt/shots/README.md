# 07z9tt: identifier validation screens (mfsh20, 4h2hht, 819enw) for the owner's approval

Shot on slot a, branch feat/gwn5mm-hold-dependents: shots 01-10 at 841aba071, 11-14 at 82316a3b4. Both are
master e98ac75fb plus gwn5mm, which changes only the import's batch handling and touches no identifier screen.
Viewport 1440x1000, Chromium, signed in as admin. Slot a holds Norway data.

Set up for the shots:
- A hierarchical type, branch_path (levels region.district.unit), so the list shows levels in Type.
- Two legal units carrying old-register statistical numbers that do not fit today's format: 45901 (HÅKON
  BJØRNHOLT, unit 26) and 45902 (INDISKA 1901 AS, unit 27). Two others carry NO100001 and NO100002.
- Both rules were set through the screens below, so slot a now has them:
  - tax_ident: digits exactly 9 plus mod11_weights_2_7.
  - stat_ident: ^[A-Z]{2}[0-9]{6}$ with the message "stat_ident: two capital letters and six digits, such as NO123456".

| File | What to look at | URL |
|------|-----------------|-----|
| 01-types-list-levels-in-type.png | The type list before any rule. The hierarchical type shows its levels in the Type column ("hierarchical: region.district.unit"); there is no separate Levels column (819enw). The Value rule column is empty. | https://a.statbus.org:3041/admin/external-idents |
| 02-tax-ident-editor-check-values-off.png | Editing tax_ident. Under Type, Regular and Hierarchical each have a one-line explanation. The Value rule section is one line while Check values is off. Save and Cancel are visible (819enw). | https://a.statbus.org:3041/admin/external-idents (pencil on Tax Identifier) |
| 03-tax-ident-rule-pick-validate-check-function.png | Check values is on. The left side is where you pick: Digits, exactly 9 (written as ^[0-9]{9}$), the message, and the check function. The dropdown names the function with its "Used by" text, and its description is shown below it. The right side is where you validate: each test value with its answer from the database. 123456785 passes. 123456789 fails on the check digit, with the function's reason and comment. 12345678 and 5n243022m fail the expression (4h2hht, mfsh20). | same |
| 04-tax-ident-preview-stored-values-that-fail.png | "Check stored values against this rule" lists the stored values that fail before anything changes: 7283 values in this Norway sample, which holds many test-made numbers such as 250000001. The button says "Apply rule and exempt 7283 values" (mfsh20 confirm step). | same |
| 05-tax-ident-applied-exemptions-listed.png | After applying: "Rule applied. 7283 stored values were exempted." Exempted values are listed, each with the reason "present before the rule of 2026-12-17". | same |
| 06-stat-ident-custom-expression-explained.png | stat_ident with Custom expression ^[A-Z]{2}[0-9]{6}$, explained line by line under the field. It has its own message. Test values: NO123456 passes; 45901 and no123456 fail with that message (mfsh20). | https://a.statbus.org:3041/admin/external-idents (pencil on Statistical Identifier) |
| 07-stat-ident-preview-two-old-values-fail.png | The preview finds the two old-register numbers, 45901 (legal_unit 26) and 45902 (legal_unit 27), and offers "Apply rule and exempt 2 values". | same |
| 08-stat-ident-applied-exemptions-with-reason.png | Applied: 45901 and 45902 are listed as exempted, each "present before the rule of 2026-12-17". | same |
| 09-types-list-with-rules.png | The list after both rules: the Value rule column shows ^[0-9]{9}$ and ^[A-Z]{2}[0-9]{6}$. | https://a.statbus.org:3041/admin/external-idents |
| 10-tax-ident-saved-rule-one-line-summary.png | Reopening tax_ident: a saved rule shows as one line, "Digits, exactly 9 · mod11_weights_2_7", with an Edit rule button (819enw). | https://a.statbus.org:3041/admin/external-idents (pencil on Tax Identifier) |
| 11-form-edit-stat-ident-refused.png | A form edit that the rule refuses: changing INDISKA 1901 AS's statistical identifier from 45902 (exempted) to 45999. The red toast reads "failed to update stat_ident: stat_ident: two capital letters and six digits, such as NO123456"; the stored value stays 45902 (mfsh20). | https://a.statbus.org:3041/legal-units/27 |
| 12-form-edit-tax-ident-check-digit-refused.png | The same unit's tax identifier, edited from 987375507 to 987375508, is refused by the check function. The toast gives the check-digit reason with the function's comment (4h2hht). | https://a.statbus.org:3041/legal-units/27 |
| 13-import-refused-rows-and-exempted-row-imported.png | An import of 5 rows. Row 1 (HÅKON BJØRNHOLT, stat_ident 45901, exempted) is processed: an exempted value imports unchanged. Row 2 (931000012, NO200001) is processed. The errors are in each identifier's own column, with the type's message and a warning mark on the cell: row 3 has tax_ident 123456789 (check digit); rows 4 and 5 have stat_ident 45903 and NO2, new old-style values that are not exempted. Counts: 2 ok, 3 err. | https://a.statbus.org:3041/import/jobs/import_job_07z9tt_rules/data |
| 14-unit-with-exempted-value-and-branch-path-levels.png | Unit 26 keeps its exempted 45901. Its branch path is shown in named levels: Region NORTH, District OSLO, Unit 001. | https://a.statbus.org:3041/legal-units/26 |

Seen while shooting, for the owner to judge (not changed):
1. The check function's failure message is long. It repeats the function's whole COMMENT after the reason (shots 03, 12, 13). A shorter form would be the reason alone, with the comment behind an info icon.
2. The toast on a refused form edit repeats the code: "failed to update stat_ident: stat_ident: ..." (shots 11, 12).
3. The list's Value rule column shows only the expression and not the check function (shot 09). The editor's summary shows both (shot 10).
4. Nothing on the unit page marks a value as exempted (shot 14); the type's admin page lists it (shot 08).
5. In the dev server, opening /legal-units/<id>/general-info directly shows "Something went wrong": the React dev-only performance-measure error "Fallback cannot have a negative time stamp". /legal-units/<id> works, and the shots use it.
