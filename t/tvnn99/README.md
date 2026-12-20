# tvnn99: Analyse again, shots 1

Import job 22 on slot d (branch feat/tvnn99-analyse-again, commit b22139317) names two sector codes the register lacked. After the codes were added, the job was analysed again from the command palette. All shots are 1440x1000, signed in as admin.

## 01-job-before-analyse-again.png
The job waits for review: 3 rows warn about the unknown sectors 9998 and 9999, and 1 row is OK.

## 02-palette-offers-analyse-again.png
Once the sectors exist, the palette offers "Analyse again" for this job, highlighted the way the exemption flow will open it (suggestAnalyseAgain). The clone actions are still listed below it.

## 03-job-after-analyse-again.png
The same job, analysed again: all 4 rows are OK and no warnings remain. It waits for review again; nothing was processed.
