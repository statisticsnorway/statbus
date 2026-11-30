/**
 * The guides on the About page (4tab5b), chosen from doc/ for their reader from the
 * inventory of 2026-11-29 (tmp/about-doc-inventory.md, task 4tab5b Notes), in reading order: users
 * go from task to concept to specifics; operators follow an installation's life. Developer and
 * SSB-hosting documents are left out. Each links to the document at the running version.
 */
export interface Guide {
  title: string;
  summary: string;
  /** The document's path in the repository, with a #section when the guide is one part of it. */
  path: string;
}

export const USER_GUIDES: readonly Guide[] = [
  { title: "User guide", summary: "Access levels, the web interface, the order to load data in, demo data, users and API keys.", path: "doc/USAGE.md" },
  { title: "Methodological guideline", summary: "Statistical units (establishment, legal unit, enterprise, groups), their attributes and how they are maintained.", path: "doc/METHODOLOGICAL_GUIDELINE.md" },
  { title: "Domain models", summary: "What is observed (legal, physical) and what StatBus derives from it (statistical units, power groups).", path: "doc/DOMAIN-MODELS.md" },
  { title: "Primary units", summary: "What an enterprise takes from its primary legal unit or establishment.", path: "doc/primary-units.md" },
  { title: "Power groups", summary: "Ownership and control between legal units, and why they are not called enterprise groups.", path: "doc/power-groups.md" },
  { title: "Importing data", summary: "Import definitions, jobs, their stages, data sources and modes.", path: "doc/import-system.md" },
  { title: "Integrating with StatBus", summary: "The REST API and direct PostgreSQL access, for analysts using R, Python and other tools.", path: "doc/INTEGRATE.md" },
];

export const OPERATOR_GUIDES: readonly Guide[] = [
  { title: "System requirements", summary: "What a server needs to run StatBus.", path: "doc/system-requirements.md" },
  { title: "Preparing the host", summary: "Hardening Ubuntu LTS and creating the accounts, once per server.", path: "doc/setup-ubuntu-lts.md" },
  { title: "Installing StatBus", summary: "Installing on Ubuntu 24.04 or 26.04 LTS with ./sb install.", path: "doc/install-statbus.md" },
  { title: "Running an installation", summary: "Configuration, backup and restore, logs, users and uninstalling.", path: "doc/DEPLOYMENT.md" },
  // Operations an operator returns to often get their own entry (owner 2026-11-29 17:10).
  { title: "Certificates", summary: "Installing and renewing the site's TLS certificate with ./sb cert install, and checking it.", path: "doc/DEPLOYMENT.md#custom-tls-certificates" },
  { title: "Health and monitoring", summary: "./sb monitor: one health reading (services, site and certificate, disk, backups, upgrader, worker), what each answer asks of you, and connecting Nagios, Icinga, Zabbix or Uptime Kuma.", path: "doc/monitoring.md" },
  { title: "Upgrading", summary: "Upgrade from the web interface with the footer's Upgrade button; if an upgrade fails, run ./sb install again to recover.", path: "doc/upgrades.md#how-to-upgrade" },
  { title: "Security", summary: "The security model for IT decision makers: signed releases verified on the server.", path: "doc/SECURITY.md" },
];
