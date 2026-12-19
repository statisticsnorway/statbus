# 8rjgej shots (1440x1000, slot a, branch feat/8rjgej-release-region)

Setting: 99 Uoppgitt was regular and two units were on it; the file marks it missing.

01 Upload Regions check: "2 units use 99 Uoppgitt; marking it missing moves them to no region." Upload says what it does: "Move 2 units to no region and upload". Nothing is stored before it is pressed.
02 After Upload: the unit's History shows the move as its last edit, "Region 99 Uoppgitt released to no region", by E2E Admin with the time.
03 The unit's Physical Location: No region, country Norway kept, flagged as missing a region.
04 Regions: 99 Uoppgitt is now kind Missing.

A script that uploads 99,missing without the step is refused: "Region 99 is used by 2 unit(s), so it can't become missing (no region). Run public.region_release_units('99') first to move them to no region, or keep its kind" (test/sql/479).
