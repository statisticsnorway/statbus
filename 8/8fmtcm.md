---
id: 8fmtcm
title: "Install behind an outbound proxy, with the domains it must allow"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzd"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
A standalone server installs and upgrades through the organisation's outbound proxy, and setup writes the domains to allow.

## Purpose
Owner 2026-12-02: an installation cut the server's internet to air-gap it; StatBus needs some internet. Their network allows outbound traffic only through a proxy with an allow list, so the operator needs to tell StatBus about the proxy (if it is not transparent) and needs a file of every domain StatBus uses, to hand to whoever runs the proxy.

## Principle
Asked once in setup, like everything else setup asks: 'Does this server reach the internet through a proxy? Its URL? Does it need an allow list?' The answer lives in .env.config and reaches every program that goes out (apt, Docker pulls, git, curl in install.sh, ./sb, the upgrade service). The allow list is generated from what StatBus actually contacts, one domain per line with what it is for, written to a file and named in setup's summary. Without a proxy nothing changes. A transparent proxy needs only the list. Mirrors and Kubernetes are wmjjy4's.

## Details
No proxy support today (no HTTPS_PROXY in install.sh, ops/setup-ubuntu-lts.sh, cli/internal). Domains seen: github.com, api.github.com, raw.githubusercontent.com, ghcr.io and its blob host, download.docker.com, mirrors.edge.kernel.org, the Ubuntu archive, statbus.org, install.crowdsec.net, Let's Encrypt, hooks.slack.com (optional). The list must be proved by running, not by grep. Related: ck1crs (no internet must not wedge), wmjjy4 (Kubernetes with Zot/Squid). Test box: ops/manual-box.sh.

## Depends on

## Acceptance
- [ ] [Owner] says whether the installation's proxy is transparent or explicit, and approves the setup questions and the allow list file's format; answers recorded in Notes
- [ ] On the manual box, all direct egress blocked and a Squid proxy allowing only the generated list: setup, install, check for releases and an upgrade to a newer release succeed; recorded
- [ ] With one domain removed from the proxy's list, the step that needs it fails with a message naming that domain; recorded
- [ ] Setup's summary names the allow list file, and the install guide documents the proxy questions and the list

## Notes
