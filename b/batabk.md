---
id: batabk
title: "Statistical variables page shows own values and the summed ones"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzztl"
created: 2026-11-29
updated: 2026-11-29
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T19:41"
---

## Goal
The Statistical variables page shows under each own value its Σ total as the Links tree does, with max(...) only when max applies.

## Purpose
Owner 2026-11-29 09:20: the Links page already shows the relationship well (own 32 175 and Σ 32 175 on the legal unit, Σ on the enterprise); the Statistical variables page should show the same thing: your own values and the others summed into you. Without it an enterprise derived from its legal units shows a number with no source, and an empty turnover gives no hint whether nothing was reported or nothing was summed.

## Principle
Reuse the Links tree's display exactly (Σ value, total-formula's max(own, establishments) only when max applies, the TotalRuleInfo popover); no new layout, no list of contributing units. Read totals from statistical_unit stats_summary via /rest. Own values stay editable; the Σ line is read-only. The person sees what is summed below the unit and what max decides, so they can adjust their own number.

## Details
Seen by the owner on BERGEN KOMMUNE, enterprise 775172 (2026 frame). Links page with View details: the enterprise shows Σ 32 175 employees, and its primary legal unit shows 32 175 own and Σ 32 175. Statistical variables page (/enterprises/775172/statistical-variables): one input of 32175, Turnover empty, and a note 'Derived from the primary legal unit'. No own/summed split and no contributors. Open design questions for the owner: which unit types get the split (enterprise and legal unit, possibly enterprise groups), how to list contributors when there are many, and what a blank own value with a nonzero sum shows.

## Depends on

## Acceptance
- [ ] ~~On a legal unit with establishments, and on an enterprise, the Statistical variables page shows each variable's own value and its Σ total, and names the units that contribute to the total; checked in Firefox on test.statbus.org with BERGEN KOMMUNE~~ (not relevant: Owner 2026-12-02 19:02 narrowed scope: no contributors list; replaced by checks 3-5, hibiscus, 2026-12-02)
- [ ] ~~The owner has approved the design (layout, which unit types, many contributors, blank own value) before it is built~~ (not relevant: Owner approved the narrowed design 2026-12-02 19:02 (Notes), hibiscus, 2026-12-02)
- [x] On a legal unit with establishments, the Statistical variables page shows the own value and under it 'Σ N' for a sum variable and 'Σ N = max(own, establishments)' for a max variable, with the same ⓘ popover as the Links tree; a unit test of the display is red before and green after
- [x] On an enterprise the page shows its Σ for each variable the same way, read-only
- [x] Checked in Firefox on a slot with real data (a sum and a max variable)

## Notes

file:paste-1023.png (131548 bytes, sha256:a16858b4) pasted from the clipboard in hug tui

file:paste-1023-2.png (265515 bytes, sha256:c72c3b34) pasted from the clipboard in hug tui

Owner 2026-12-02 19:02 narrowed the scope: the Links tree stays as it is (max shown when applied, sum plain; the owner rejected hiding the formula there). On the Statistical variables page show the same succinct Σ line under each own value; no contributors list. Design is approved by this decision.


Delegated 2026-12-02 19:32 to hog in statbus_test (free after f51dxt), instead of waiting for stallion.
Worker 6567f5d8: StatTotalLine under each own value on legal unit and enterprise Statistical variables pages; TotalLine extracted from topology-item so the Links tree and the page render the same Σ line + TotalRuleInfo; max formula shown only when rule max decided. Unit test statistical-variables-total.test.tsx red 4/4 failed before (tmp/batabk-red.log), green 4/4 after; full jest 750 passed. e2e tests/e2e/statistical-variables-total.spec.ts passed Chromium and Firefox on test.statbus.org:3031 (LU CHSNOR AS: 'Σ 26 = max(26, 26)' + ⓘ; its enterprise: Σ with 'Σ = Σ legal units'). Screenshots tmp/batabk-{lu,ent}-{chromium,firefox}.png. Gap: no unit in this slot has turnover (stats_summary has no turnover anywhere), so the sum variable's plain 'Σ N' is only covered by the unit test.
landed 6567f5d on master 2026-12-02: app: Statistical variables page shows each variable's Σ as the Links tree does…
Review (hibiscus 19:40): 6567f5d8 accepted for max (CHSNOR AS 'Σ 26 = max(26, 26)' with popover, Firefox and Chromium; enterprise read-only Σ). The plain sum line gets a browser check too: hog enters turnover on CHSNOR AS and an establishment through the app and screenshots it.
Worker 9e53b684f: gap closed. Entered turnover through the app (Playwright UI, tmp/batabk-enter-turnover.spec.ts): CHSNOR AS legal unit 310769 = 1000, its establishment 193998 = 234; worker derived stats_summary turnover sum 1234 within ~30s. LU page shows plain 'Σ 1 234' (data-total-formula empty) with the sum ⓘ ('Turnover: Σ = legal unit + Σ establishments'). e2e extended with a sum-variable test; both tests pass in Chromium and Firefox (tmp/batabk-sum-e2e-*.log). Screenshots tmp/batabk-sum-chromium.png, tmp/batabk-sum-firefox.png.
landed 9e53b68 on master 2026-12-02: app: e2e checks a sum variable's plain Σ on the Statistical variables page…
check 3: 6567f5d8: legal unit CHSNOR AS shows own value and 'Σ 26 = max(26, 26)' for employees (max) and 'Σ 1 234' for turnover (sum: 1000 own + 234 establishment) with the Links tree's ⓘ popover; statistical-variables-total.test.tsx 4/4 red before, green after
check 4: Enterprise page shows its Σ read-only with 'Σ = Σ legal units' popover (tmp/batabk-ent-*.png)
check 5: statistical-variables-total.spec.ts (max and sum, 9e53b684) green in Chromium and Firefox on test.statbus.org:3031; tmp/batabk-{lu,ent,sum}-{chromium,firefox}.png
## History
- 2026-12-02T19:31 todo -> doing/active (take with pprqev)
- 2026-12-02T19:41 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T19:41 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T19:41 doing/review -> done (done); was doing_since: 2026-12-02T19:31; doing_with: pprqev; review_by: rabbit; review_since: 2026-12-02T19:41
