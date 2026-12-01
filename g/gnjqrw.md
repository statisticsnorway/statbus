---
id: gnjqrw
title: "Serve the installed documentation from the app, rendered as StatBus pages"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzl"
created: 2026-11-29
updated: 2026-11-29
---

## Goal
The guides on About open from the installation's own doc/, rendered in StatBus's layout, without GitHub.

## Purpose
Owner 2026-11-29 18:07-18:21: every installation is a checkout of its version, so its doc/ already matches what runs; serving it locally works offline (closed networks) and stays version-true. Optional: GitHub links at the running version work today, so this is an improvement, not a fix.

## Principle
Caddy mounts doc/ read-only, as it already mounts ops/maintenance and tmp/; only the guides chosen for users and operators are served, never developer or agent notes. The app renders the Markdown in its own layout with a proper formatter (headings, tables, code blocks, links between guides kept inside the app, diagrams), so the guides read as part of StatBus. Reachable without login, as /monitor is, since operators need them when the app is in trouble.

## Details
About's guide list: app/src/app/about/guides.ts (paths into doc/, some with #anchors); links today use docAtVersion/runningDocsRef in app/src/lib/running-identity.ts. Caddy mounts in caddy/docker-compose.yml (ops/maintenance -> /maintenance-page, tmp -> /statbus-tmp) and handle blocks in caddy/templates/*.caddyfile.tmpl. Penguin's inventory of doc/ (user/operator/developer/archive) is in task 4tab5b Notes and tmp/about-doc-inventory.md. Formatter candidates: react-markdown with remark-gfm and rehype-slug (GitHub-compatible anchors, which guides.test.ts already checks).

## Depends on

## Acceptance
- [ ] Opening a guide from About shows it inside StatBus, rendered (tables, code, headings), with its anchor honoured, on the test slot in Firefox
- [ ] A link from one guide to another stays inside the app; a document not on the guide list is not served (request answered 404)
- [ ] [Owner] Approves the look of a rendered guide in Firefox

## Notes
