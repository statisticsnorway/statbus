---
id: w3ypj2
title: "The app has a Playwright setup that tasks' browser checks run on"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-11-28
updated: 2026-11-28
---

## Goal
app/ has a Playwright config, sign-in fixture and specs, run by a pnpm script and CI, so a browser check is a committed spec.

## Purpose
x9v924, 2tsdqp check 6, 3y64xw check 3 and ppvxg2 ask for Playwright tests, but the project has none; agents write throwaway tmp/ scripts that are never rerun.

## Principle
One setup: @playwright/test as an app dev dependency, specs under app/tests/e2e, a fixture signing in a seeded test user, assertions on data-* attributes; no secrets in the repo.

## Details
Shape to follow: ~/ssb/statbus_test/tmp/ppvxg2-reports-map-selftest.mjs (Hibiscus). @playwright/test is only a peer entry in pnpm-lock; browsers are cached in ~/Library/Caches/ms-playwright.

## Depends on

## Acceptance
- [ ] pnpm run test:e2e runs a committed spec that signs in and opens Import against local dev
- [ ] A CI job runs the e2e specs on push and its status is visible on the commit

## Notes
