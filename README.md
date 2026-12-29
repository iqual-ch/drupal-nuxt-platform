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

`make upgrade` and the `upgrade.yml` workflow run a JSON payload with [`upgrader.sh`](./assets/replace/.github/actions/upgrade/upgrader.sh), which lists the supported actions at the top. This one updates ICMS to one exact release on both stacks:

```json
{
  "operations": [
    {"action": "icms:update", "data": "1.7.4"},
    {"action": "commit", "data": "Update ICMS to 1.7.4"}
  ]
}
```

* **Operations** have an `action` and, depending on it, `data` (one value or an array), `key` and `options` (an array with one argument per element, or a one-line string that is split on whitespace).
* **Guards** skip an operation unless they match: `match` (package in `composer.json`), `matchLock` (package in `composer.lock`), `matchFrontend` (package in `dependencies` or `devDependencies` of `frontend/package.json`), `matchName` (project name), `matchExtension` (extension in the exported config). Each has an `…Inverse` counterpart.
* **Platform version:** `matchFrontend`, `bun:add`, `bun:remove` and `frontend:patch-remove` need `iqual/drupal-nuxt-platform` 1.8. Releases before it run an operation with a `matchFrontend` guard unguarded, and skip an unknown action without failing. A payload cannot check this: select the projects by their locked version.
* **Validation:** a malformed payload, an unsupported action, or a `matchFrontend` guard or `data` of `bun:add`, `bun:remove` and `frontend:patch-remove` that is not a package name, even behind a guard, fails the run before the first operation. An operation that fails stops the run, except `phpcbf` and `commit`.
* **`patch-*`** actions fail without `szeidler/composer-patches-cli`. Only `patch-remove-all` warns and continues, so that one payload can remove all patches of a package across the fleet.
* **`bun:add`**, **`bun:remove`** and **`bun:update`** run that Bun command in `frontend/`. `bun:add` takes names with or without a version (`example@^1.2.3`, no spaces) and also moves an installed package to another version; without one it takes the latest release at the time of the run. `bun:remove` takes bare names.
* **`frontend:patch-remove`** deletes all patches of the named packages in `frontend/patches/` and reinstalls all packages; it ignores `options`. Without a patch it does nothing, so one payload fits the whole fleet.
* **Frontend patches:** a patch that does not apply, or whose package is gone, stops `icms:update`, the `bun:*` actions and `frontend:patch-remove`. Remove obsolete patches before the update, all in one `frontend:patch-remove` operation. If a release changes an ICMS patch but not the patched package, `bun:update` needs `"options": "--force"`, which `icms:update` sets itself.
* **`icms:update`** runs `make update-icms VERSION=…`: all ICMS packages of both stacks move to exactly that release, others change only where it requires it, followed by the database updates, the config export and the GraphQL schema.
  * **Versions:** `X.Y.Z` or `X.Y.Z-rc.N`, of the installed or the next minor. A skipped minor, another major, a downgrade (a candidate is older than its release) and a version Composer does not find stop the run before anything is changed. A `~X.Y.Z` constraint has to be widened by hand before a release of the next minor.
  * **Minor:** Drupal core and many contrib packages move too. The manual steps of `UPGRADE-X.Y.md` are not part of the action. Those needed before the update belong in operations before it, or in the project beforehand.
  * **Release candidate:** the caret and tilde constraints of the ICMS packages in `composer.json` are raised to `X.Y.Z` with their operator kept, so that a later update cannot go back to the previous release. On a patch candidate, move on with `make update-icms VERSION=…` and not with `make update` until the release exists: a plain update can move Drupal to a candidate of the next minor while the frontend stays.
  * **After a stop before the database updates** (e.g. a patch does not apply), restore `drupal/composer.json` and `drupal/composer.lock` with git, run `ddev composer install` and check `git status` for files the scaffold wrote.
  * **After a stop in the frontend part** (e.g. a frontend patch does not apply, or a GraphQL document of the project does not fit the new schema), the Drupal part is done but nothing is committed. Fix the cause and run the same command again.
* **`updatedb`** and **`pm:enable`** run through `ddev drush-en`, like the database updates of `make update`.
* **The workflow** takes the payload as raw JSON. JSON escaped for a double-quoted bash string works too. Its `require`, `remove`, `enable` and `uninstall` inputs each run that operation, with the input as one argument (e.g. `vendor/package:1.1.2 as 1.2`). After `enable` and `uninstall`, `config:export` and `frontend:schema` follow; a payload runs exactly as given. Several packages need a payload with a `data` array.

A payload without `icms:update` that changes Drupal's GraphQL schema (updated packages, `updatedb`) has to leave `frontend/schema.graphql` up to date, or the "Build Drupal" check of `testing.yml` fails on the stale schema:

* The `bun:*` actions and a `frontend:patch-remove` that finds a patch download the schema from the running Drupal, as `make update` does. After `updatedb`, the updated documents are validated against the updated schema.
* A payload without one of them after `updatedb` needs `{"action": "frontend:schema"}` before `commit`. It runs `make frontend-schema` on the host.

All of them stop the run when a frontend GraphQL document no longer validates against the new schema.

A run uses the `upgrader.sh` that was in the project when it started: a new action is usable from the first run that starts on the platform version that ships it.
