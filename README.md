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
* `runtime.*` — PHP, database, Node.js and Memcached runtime settings.
* `workflows.*` — feature flags for the shipped CI/CD workflows.
* `ai.*` — feature flags for AI assistant integration (`AGENTS.md`, Claude, Copilot).
* `deployment` / `platformsh_config.*` / `drupal_spot` — hosting integration (Platform.sh/Upsun).

## Upgrade payloads

`make upgrade` and the `upgrade.yml` workflow run a JSON payload with [`upgrader.sh`](./assets/replace/.github/actions/upgrade/upgrader.sh), which lists the supported actions at the top. This one updates only the ICMS packages of both stacks to one patch release:

```json
{
  "operations": [
    {"action": "icms:update", "data": "1.7.4"},
    {"action": "commit", "data": "Update ICMS to 1.7.4"}
  ]
}
```

* **Operations** have an `action` and, depending on it, `data` (one value or an array), `key` and `options` (an array with one argument per element, or a one-line string that is split on whitespace).
* **Guards** skip an operation unless they match: `match` (package in `composer.json`), `matchLock` (package in `composer.lock`), `matchName` (project name), `matchExtension` (extension in the exported config). Each has an `…Inverse` counterpart.
* **Validation:** a malformed payload or an unsupported action, even behind a guard, fails the run before the first operation. An operation that fails stops the run, except `phpcbf` and `commit`.
* **`patch-*`** actions fail without `szeidler/composer-patches-cli`. Only `patch-remove-all` warns and continues, so that one payload can remove all patches of a package across the fleet.
* **`icms:update`** runs `make update-icms VERSION=X.Y.Z`: all ICMS packages move to exactly that release, others only as far as it requires, followed by the database updates, the config export and the GraphQL schema. Only patch releases of the installed minor are supported so far: another minor or major needs `make update`, a release candidate `make update STABILITY=rc`. Those and a downgrade of `iqual/icms_core` fail the run before anything is changed.
* **`updatedb`** and **`pm:enable`** run through `ddev drush-en`, like the database updates of `make update`.
* **The workflow** takes the payload as raw JSON. JSON escaped for a double-quoted bash string works too. Its `require`, `remove`, `enable` and `uninstall` inputs each run that operation, with the input as one argument (e.g. `vendor/package:1.1.2 as 1.2`). After `enable` and `uninstall`, `config:export` and `frontend:schema` follow; a payload runs exactly as given. Several packages need a payload with a `data` array.

A payload without `icms:update` that changes Drupal's GraphQL schema (updated packages, `updatedb`) has to leave `frontend/schema.graphql` up to date, or the "Build Drupal" check of `testing.yml` fails on the stale schema:

* `bun:update` after `updatedb` downloads the schema in its install, as `make update` does: the updated documents are validated against the updated schema.
* A payload without `bun:update` needs `{"action": "frontend:schema"}` after `updatedb` and before `commit`. It runs `make frontend-schema` on the host.

Both stop the run when a frontend GraphQL document no longer validates against the new schema.

A run uses the `upgrader.sh` that was in the project when it started: a new action is usable from the first run that starts on the platform version that ships it.
