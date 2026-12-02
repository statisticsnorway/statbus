---
id: 4tab5b
title: "An About page that explains this installation, its use and its operation"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzvj"
created: 2026-11-29
updated: 2026-11-29
model: "claude-opus"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-11-29T22:34"
done_release: "v2026.12.0"
---

## Goal
An About page says what StatBus is, names this installation's country, and lists this version's user and operator guides.

## Purpose
Owner 2026-11-29 14:32-14:42: information about StatBus is spread over statbus.org and doc/, while a user or operator needs what is true of their own installation, at its version. The footer's GitHub and globe icons say little; one About page reached from StatBus's logo can hold them with words.

## Principle
One page: what StatBus is (with the UN and Eurostat references), this installation's country in bold, then the guides that ship with the running version, chosen from doc/ for their reader (users, operators), not the developer material, each opening on GitHub at that version. statbus.org and the source code close the page. Installation facts (variables, data sources, time frames) are left out: the owner found they made the page a dashboard.

## Details
doc/ has 61 entries, much of it developer and agent material (development-reference, migration procedure, agentic-methodology), alongside user-facing guides (METHODOLOGICAL_GUIDELINE.md, import-system.md, primary-units.md, power-groups.md) and operator guides (install-statbus.md, DEPLOYMENT.md, CLOUD.md, recovery/). The footer's StatBus logo will lead here (p9xte6 prototype, proto/p9xte6-logo-flag). Step 1, delegated: categorise every file in doc/ as user, operator, developer or archive, with a one-line summary and whether it is current, in tmp/about-doc-inventory.md and a note here. Step 2, with the owner: the /about framework with its four sections. Step 3: fill the sections from the inventory.

## Depends on

## Acceptance
- [x] Every file in doc/ is categorised (user, operator, developer, archive) with a one-line summary and a currency verdict, recorded in Notes
- [ ] ~~/about shows this installation's country, name, version, activity standard, variables, data sources and time frames read live, seen in Firefox on the test slot~~ (not relevant: owner 2026-11-29: About is one page of what StatBus is and its guides, without installation facts (country stays, in bold, in the opening sentence); the live facts are not wanted there, hibiscus, 2026-11-29)
- [x] /about lists the user and operator guides for this version, then statbus.org and the source code, each link opening; seen in Firefox
- [x] [Owner] Approves the page in Firefox

## Notes


Step 1 inventory in tmp/about-doc-inventory.md: 61 entries = user 11, operator 17, developer 28, archive 5. Users (order): USAGE, METHODOLOGICAL_GUIDELINE, DOMAIN-MODELS, primary-units, power-groups, import-system (+INTEGRATE optional). Operators: system-requirements, install-statbus, DEPLOYMENT, upgrades, SECURITY, setup-ubuntu-lts. Unsure: USAGE.md GraphQL/cloud-testing/FAQ sections unverified; import-system half internals; CLOUD/hetzner/host-firewall SSB-only; analysis/ holds an empty file.
check 1: All 61 doc/ entries categorised with summary and currency in tmp/about-doc-inventory.md; sb commands named in operator guides verified in cli/cmd
landed 40dad7d on master 2026-11-29: app: the About page framework; StatBus's logo at the foot leads to it (4tab5b…
landed 0ac63ec on master 2026-11-29: app: About is StatBus itself, Documentation holds the guides at the running…
landed ec7533f on master 2026-11-29: app: About is one short page: what StatBus is, with statbus.org and the source…
landed ea09676 on master 2026-11-29: app: About links 'statistical business register' to the UN Guidelines, then says…
landed 719f35d on master 2026-11-29: app: About names both canonical works and the country in bold; the menu teaches…
landed b2f8767 on master 2026-11-29: app: the menu's keys follow the computer, and leave the menu itself; About reads…
landed bf48cf6 on master 2026-11-29: app, doc: About lists Certificates and Health and monitoring as operations of…
landed 15fdf1b on master 2026-11-29: doc, app: monitoring gets its own guide, upgrades lead with the web interface…
landed ed772dd on master 2026-11-29: ci, app: the app tests see the repository's doc/; the footer's version opens in…
check 3: master ed772dda3: /about lists 7 user and 6 operator guides at the running version's tag (runningDocsRef/docAtVersion), then statbus.org and GitHub; guides.test.ts asserts every link names an existing file and heading; seen in Firefox on :3031 21:33
check 4: jhf approved the page during the walkthrough (wording settled with him: 'as described by', Norway's in bold, 'read more at statbus.org'), and at 21:33 'Nice, let's clean up' in answer to closing 4tab5b
Follow-up 97b1a56fe on master: About's header formatted as its sections (logo beside the heading, one left margin), owner asked 23:23, OK 23:24 on :3031.
shipped in v2026.12.0 (40dad7d)
## History
- 2026-11-29T15:43 todo -> doing/active (take)
- 2026-11-29T19:11 handed to rabbit: penguin's session went silent (last seen 2026-11-21 10:15)
- 2026-11-29T22:34 doing/active -> done (done); was doing_since: 2026-11-29T15:43
