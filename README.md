# iqual Drupal Nuxt Platform

Project asset package for the iqual internal developer platform's decoupled Drupal + Nuxt integration. It is the counterpart to [`iqual/drupal-platform`](https://github.com/iqual-ch/drupal-platform) for decoupled projects.

This package contains no PHP code. It ships versioned project scaffolding assets — `Makefile`, `.ddev/` configuration, CI/CD workflows, hosting configuration, IDE settings, and QA tooling — that are templated into consuming repositories by the [`iqual/project-scaffold`](https://github.com/iqual-ch/project-scaffold) Composer plugin on every `composer install`/`update`. Updating this package **is** the maintenance operation: bump the dependency and all managed files are reconciled.

## Usage

For ICMS projects the package is installed automatically as a dependency of the [`iqual/icms_core_dev`](https://github.com/iqual-ch/icms_core_dev) metapackage. For other decoupled Drupal + Nuxt projects, require it as a development dependency:

```bash
composer require --dev iqual/drupal-nuxt-platform
```

Configure the scaffolding in `extra.project-scaffold` (the interactive questions will populate this on first run):

```json
"extra": {
    "project-scaffold": {
        "allowed-packages": [
            "iqual/drupal-nuxt-platform"
        ],
        "locations": {
            "project-root": "..",
            "app-root": ".",
            "web-root": "docroot"
        },
        "name": "example"
    }
}
```

Then apply the scaffolding:

```bash
composer project:scaffold   # re-apply with stored variables
composer project:init       # re-ask all questions, then apply
```

## Asset modes

| Directory | Mode | Behavior |
| --- | --- | --- |
| `assets/add` | add | Created once, never overwritten |
| `assets/replace` | replace | Fully managed, always overwritten (empty render deletes the file) |
| `assets/merge` | merge | Structurally merged into existing files (YAML/JSON/env/line) |

## Configuration

All variables live in the consuming project's `composer.json` under `extra.project-scaffold` and can be changed at any time (re-run `composer project:scaffold` afterwards). See [`docs/configuration.md`](./docs/configuration.md) for the full reference.

Notable variables:

* `name` — project code name (replaces e.g. the DDEV project name).
* `url` — live URL of the website.
* `monorepo` — `true` only in the ICMS development monorepo; toggles workspace-specific behavior (e.g. `@workspace:*` frontend dependencies).
* `routing.cache` — `none` (default) or `varnish`: optional Varnish cache in front of the frontend (Upsun Medium plan; new projects get the Medium container sizes instead of the Small ones).
* `routing.www` — `true` serves the frontend on `www.` (new projects' `.platform/routes.yaml`).
* `runtime.*` — PHP, database, Node.js, Elasticsearch and Memcached runtime settings.
* `workflows.*` — feature flags for the shipped CI/CD workflows.
* `ai.*` — feature flags for AI assistant integration (`AGENTS.md`, Claude, Copilot).
* `deployment` / `platformsh_config.*` / `drupal_spot` — hosting integration (Platform.sh/Upsun).

## Upgrade payloads

`make upgrade` and the `upgrade.yml` workflow run a JSON payload (`{"operations": [{"action": …}, …]}`) with [`upgrader.sh`](./assets/replace/.github/actions/upgrade/upgrader.sh); its `case` statement lists the actions.

A payload that changes Drupal's GraphQL schema (updated packages, `updatedb`) has to leave `frontend/schema.graphql` up to date, or the "Build Drupal" check of `testing.yml` fails on the stale schema:

* `bun:update` after `updatedb` downloads the schema in its install, as `make update` does: the updated documents are validated against the updated schema.
* A payload without `bun:update` needs `{"action": "frontend:schema"}` after `updatedb` and before `commit`. It runs `make frontend-schema` on the host.

Both stop the run when a frontend GraphQL document no longer validates against the new schema. `make upgrade` runs a copy of `upgrader.sh` taken before the payload's Composer steps, so a project needs a platform version with these actions when the run starts: an older script logs "Unsupported action: frontend:schema", skips it and still commits. For such projects, update the platform first (`make update` or a separate run) or regenerate the schema in a follow-up run.
