---
id: p9xte6
title: "The footer shows the installation's country flag and name"
state: "done"
type: feature
priority: "low"
assignee: ["hibiscus"]
labels: []
group: ""
rank: "00000000000e"
created: 2026-11-23
updated: 2026-11-23
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-11-29T22:34"
done_release: "v2026.12.0"
---

## Goal
The header shows the country's flag, a small StatBus mark and the installation's name, so tabs of several installations tell apart.

## Purpose
Owner 2026-11-23: with many country installations open in tabs (dev, demo, no, mz, ...), the header shows only the logo, so a user cannot see at a glance which country's register they are in.

## Principle
The flag comes from the configured country (settings.country_id, ISO alpha-2 turned into regional-indicator characters), the name from PUBLIC_DEPLOYMENT_SLOT_NAME; no image files.

## Details
Owner 2026-11-23: in the footer, more subtle than the navbar. Footer: app/src/components/footer.tsx (Github and Globe icons, 'Statbus version vX (sha)'). The app already has the name as PUBLIC_DEPLOYMENT_SLOT_NAME (layout.tsx, page title '<name> Statbus'). Windows renders flag emoji as two letters (MZ) rather than a flag; development slots with an invented code have no country flag.

## Depends on

## Acceptance
- [x] [Owner] Approves the look (flag and name, size and placement) from a screenshot on the test slot; recorded here
- [x] On an installation configured for Mozambique, the footer shows the Mozambique flag and the installation name; a Playwright test asserts both
- [x] With no country configured, the footer shows the name only and no empty flag; a test asserts it

## Questions
- 2026-11-27T15:09 question 1 by hibiscus to jhf:
  The footer now starts with the country flag and the installation name, small and grey like the version text: screenshot at statbus_test tmp/p9xte6-footer-norway.png (🇳🇴 local, then GitHub, website, version). On master as c9647bde1. Approve the look, or what should change?
  answered 2026-11-27T15:37 by jhf:
    There is no file attached to this image. I have to look at that in conjunction with you. Referencing temp file is not valid, so I'm gonna disregard that

## Notes


check 2: c9647bde1: footer.test renders an installation in Mozambique with flag 🇲🇿 (aria-label Mozambique) and its name (red on the old footer, green now; tmp/p9-footer-red.log, -green.log). Headless on the test slot with settings.country_id set to MZ: footer shows 🇲🇿 local (tmp/p9xte6-footer-mozambique.log/.png); country restored to Norway.
check 3: c9647bde1: footer.test 'with no country the footer shows the name only, with no empty flag': no role=img, text is the name only. (settings.country_id is NOT NULL, so this also covers an invented two-letter-less code via flagEmoji's null.)
landed c9647bd on master 2026-11-27: app: the footer shows the installation's country flag and name (p9xte6)
2026-11-27 14:29 (hibiscus) CI on c9647bde1 (master) all success: Images, app build & lint, Go Test, Harness Selftest, Fast Tests. Waiting on check 1, the owner's verdict on the look (question asked).
2026-11-27 14:38 (hibiscus) Owner: a tmp file is not a valid way to show the look; we look at it together in Firefox. Done at item 3 of today's walkthrough, in tab 145 (the footer is at the bottom of every page).
2026-11-27 14:43 (owner, in Firefox) Placement: flag and name should sit below the 'Statbus version' line, both adjusted to match. Alternatives he named: left of the header logo (but that reads as a language selector, which it is not), or the flag as a small subscript on the logo rather than beside it. Next: show the below-version and logo-subscript variants in Firefox.
shipped in v2026.11.7 (c9647bd)
landed 57553f5 on master 2026-11-29: app: prototype, the installation's flag as a badge on the logo, its name beside…
landed df3531d on master 2026-11-29: app: prototype, the name before the logo and the flag in its upper left quadrant…
landed 1b350f7 on master 2026-11-29: app: prototype, the country's flag as a stamp at the logo's height, from an SVG…
landed d74db6e on master 2026-11-29: app: the flag as wide as the logo; KK drawn to the 1984 construction sheet…
landed fcb647b on master 2026-11-29: app: prototype, flag and name alone at the top; logo, version, Upgrade and links…
landed a4d5f77 on master 2026-11-29: app: prototype, the name in the menu's type; the footer logo at its own size…
landed 1eda58a on master 2026-11-29: app: prototype, StatBus's logo as a superscript in the flag's upper right…
landed 21da1f5 on master 2026-11-29: app: prototype, the command palette opens from one ☰ at the top right on every…
landed 40dad7d on master 2026-11-29: app: the About page framework; StatBus's logo at the foot leads to it (4tab5b…
landed 0ac63ec on master 2026-11-29: app: About is StatBus itself, Documentation holds the guides at the running…
landed 719f35d on master 2026-11-29: app: About names both canonical works and the country in bold; the menu teaches…
landed b2f8767 on master 2026-11-29: app: the menu's keys follow the computer, and leave the menu itself; About reads…
landed ed772dd on master 2026-11-29: ci, app: the app tests see the repository's doc/; the footer's version opens in…
check 1: jhf approved the look live on master ed772dda3 (flag as a stamp at the logo's width, superscript logo, name in menu type; footer logo to /about): 'works well' during the walkthrough, and at 21:33 'Nice, let's clean up' in answer to closing p9xte6 and 4tab5b
shipped in v2026.12.0 (57553f5)
## History
- 2026-11-27T15:05 todo -> doing/active (take with j2g6wd)
- 2026-11-27T15:09 doing/active -> doing/asked (ask)
- 2026-11-27T15:37 answered asked, by jhf, for hibiscus (doing/asked -> doing/active):
  > The footer now starts with the country flag and the installation name, small and grey like the version text: screenshot at statbus_test tmp/p9xte6-footer-norway.png (🇳🇴 local, then GitHub, website, version). On master as c9647bde1. Approve the look, or what should change?
  There is no file attached to this image. I have to look at that in conjunction with you. Referencing temp file is not valid, so I'm gonna disregard that
- 2026-11-27T15:37 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-27T15:38 answer 1 acknowledged by hibiscus
- 2026-11-27T17:04 doing/active -> doing/waiting (wait)
- 2026-11-27T17:04 hibiscus read the answer: hug task wait p9xte6 "owner's placement feedback (flag and name below the version line) is next after the Reports Map in today's walkthrough"
- 2026-11-27T17:04 outcome 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-27T17:04 outcome 1 acknowledged by rabbit
- 2026-11-29T22:34 doing/waiting -> done (done); was doing_since: 2026-11-27T15:05; doing_with: j2g6wd; waiting_asked_by: hibiscus; waiting_on: owner's placement feedback (flag and name below the version line) is next after the Reports Map in today's walkthrough; waiting_since: 2026-11-27T17:04
