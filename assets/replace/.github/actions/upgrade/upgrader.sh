#!/bin/bash

# Drupal Upgrade script
#
# Requires a composer file in the APP_ROOT (default: ./app)
# Also requires a JSON_INPUT as either env var, stdin or file
#
# Usage:
#       ./upgrader.sh operation.json
# Alt:
#       cat operations.json | ./upgrader.sh
#       echo '{"operations":[{"action":"config:export"}]}' | ./upgrader.sh

set -eo pipefail

SUPPORTED_ACTIONS=(
  remove
  require
  update
  bump
  bun:add
  bun:remove
  bun:update
  frontend:patch-remove
  frontend:schema
  icms:update
  config
  rector
  phpcbf
  updatedb
  cache:rebuild
  pm:enable
  pm:uninstall
  theme:enable
  theme:uninstall
  config:export
  config:set
  project:scaffold
  drupal:scaffold
  patch-add
  patch-remove
  patch-remove-all
  patch-remote-to-local
  patch-migrate-config
  commit
  reboot
)

JSON_INPUT=${JSON_INPUT}

# Accept STDIN for pipe input.
if [[ -p /dev/stdin && ! -t 0 ]]; then
  JSON_STDIN=$(</dev/stdin)
  if [[ -n "$JSON_STDIN" ]]; then
    JSON_INPUT=${JSON_STDIN}
  fi
else
  # Accept file as an argument.
  if [[ -n "$1" && -f "$1" ]]; then
    JSON_INPUT=$(<"$1")
  fi
fi

if [[ -z "$JSON_INPUT" ]]; then
  echo "No input given!"
  echo "Usage: ./upgrader.sh operation.json"
  echo "Or by piping: cat operations.json | ./upgrader.sh"
  exit 1
fi

# Validate JSON input.
if ! jq -e . >/dev/null 2>&1 <<<"$JSON_INPUT"; then
  echo "Failed to parse JSON_INPUT. Aborting."
  jq -e . >/dev/null <<<"$JSON_INPUT"
  exit 1
fi

PAYLOAD_ERRORS=$(jq -r --arg supported "${SUPPORTED_ACTIONS[*]}" '
  ($supported | split(" ")) as $actions
  | "(@[A-Za-z0-9._~-]+/)?[A-Za-z0-9_~][A-Za-z0-9._~-]*" as $name
  | {
      "bun:add": {format: "\\A\($name)(@[^\\s]+)?\\z", text: "package names, each with or without a version"},
      "bun:remove": {format: "\\A\($name)\\z", text: "package names without a version"},
      "frontend:patch-remove": {format: "\\A\($name)\\z", text: "package names without a version"}
    } as $formats
  | if (type != "object") or (.operations | type != "array") then
      "The payload is not an object with an \"operations\" array."
    else
      .operations | to_entries[] | "Operation \(.key + 1)" as $operation | .value
      | if type != "object" then "\($operation) is not an object."
        elif (.action | type) != "string" then "\($operation) has no \"action\" string."
        elif (.action | IN($actions[]) | not) then "\($operation) has an unsupported action: \(.action)"
        elif ([.matchFrontend, .matchFrontendInverse] | map(select(. != null)) | all(type == "string" and test("\\A\($name)\\z")) | not) then
          "\($operation) has a \"matchFrontend\" guard that is no package name."
        elif $formats[.action] as $format | $format and ([.data] | flatten(1) | length > 0 and all(type == "string" and test($format.format)) | not) then
          "\($operation) (\(.action)) needs \($formats[.action].text) as data."
        else empty end
    end
' <<<"$JSON_INPUT")
if [[ -n "$PAYLOAD_ERRORS" ]]; then
  echo "Invalid payload, no operation was run:"
  echo "${PAYLOAD_ERRORS}"
  echo "Supported actions: ${SUPPORTED_ACTIONS[*]}"
  exit 1
fi

APP_ROOT=${DDEV_COMPOSER_ROOT:-drupal}
FRONTEND_ROOT=${FRONTEND_ROOT:-frontend}
COMPOSER_JSON_FILE="${APP_ROOT}/composer.json"
RSH_ROOT="${PWD}"

if [ ! -f "${COMPOSER_JSON_FILE}" ]; then
  echo "composer.json file not found. Aborting."
  exit 1
fi

if [[ -n "$RSH" && "$RSH" == "make-cli" ]]; then
  echo "Using remote shell: make cli"
fi

if [[ -n "$RSH" && "$RSH" == "ddev" ]]; then
  echo "Using remote shell: ddev"
  RSH_ROOT="/var/www/html"
fi

# Pretty print the command to be run, with proper quoting for arguments with spaces.
function log_cmd {
  local parts=()
  for arg in "$@"; do
    if [[ "$arg" =~ [[:space:]] ]]; then
      parts+=("\"$arg\"")
    else
      parts+=("$arg")
    fi
  done
  echo "${parts[*]}"
}

# Run command locally or in environment.
function rsh {
  log_cmd "$@"
  if [[ -n "$RSH" && "$RSH" == "make-cli" ]]; then
    # Make sure the arguments' value is quoted in a format that can be reused as input.
    COMMAND="${*@Q}" make cli
  elif [[ -n "$RSH" && "$RSH" == "ddev" ]]; then
    ddev exec --dir "${RSH_ROOT}" -- "${*@Q}"
  else
    eval "${*@Q}"
  fi
}

# "CONTINUOUS_INTEGRATION" makes patch-package fail on a patch that does not apply.
# Unlike "CI", it leaves "nuxt prepare" as it is: it still writes the route aliases
# into the Drupal config. The schema download is forced, as in "make frontend-update".
function rsh_bun {
  rsh env CONTINUOUS_INTEGRATION=true NUXT_GRAPHQL_DOWNLOAD_SCHEMA=true bun "$1" --cwd "${RSH_ROOT}/${FRONTEND_ROOT}" "${@:2}"
}

# "drush-en" is a DDEV command that keeps translations out of the base config.
function rsh_drush_en {
  if [[ "$RSH" == "ddev" ]]; then
    log_cmd ddev drush-en "$@"
    ddev drush-en "$@"
  else
    rsh drush "$@"
  fi
}

function require_patches_cli {
  if ! grep -q "szeidler/composer-patches-cli" "$COMPOSER_JSON_FILE"; then
    echo "The action \"${ACTION}\" needs the \"szeidler/composer-patches-cli\" package, which is not in ${COMPOSER_JSON_FILE}. Aborting."
    exit 1
  fi
}

# Check if the the string is a key in the composer requirements.
function package_required {
  MATCH_VALUE=$1
  RESULT=$(jq -r ".require + .[\"require-dev\"] | select(.\"${MATCH_VALUE}\")" "${COMPOSER_JSON_FILE}")
  [ -n "${RESULT}" ]
}

# Check if the string is an installed package (composer.lock).
function package_installed {
  PACKAGE_VALUE=$1
  RESULT=$(jq -r "(.packages + .[\"packages-dev\"])[] | select(.name==\"${PACKAGE_VALUE}\")" "${COMPOSER_JSON_FILE/.json/.lock}")
  [ -n "${RESULT}" ]
}

# Check if the the string is a key in the composer requirements.
function name_matches {
  NAME_VALUE=$1
  RESULT=$(jq -r "select(.name==\"${NAME_VALUE}\") | .name" "${COMPOSER_JSON_FILE}")
  [ -n "${RESULT}" ]
}

# Check if the string is a dependency in the package.json of the frontend.
function frontend_package_required {
  local STATUS=0
  jq -e --arg name "$1" '.dependencies + .devDependencies | has($name)' "${FRONTEND_ROOT}/package.json" >/dev/null || STATUS=$?
  if [ "${STATUS}" -gt 1 ]; then
    echo "Failed to read the dependencies in ${FRONTEND_ROOT}/package.json. Aborting."
    exit 1
  fi
  return "${STATUS}"
}

# Check if the the string is an installed drupal extension.
function drupal_extension_installed {
  EXTENSION_VALUE=$1
  CORE_EXTENSION_FILE="$(find "${APP_ROOT}/" -maxdepth 8 -type f -name "core.extension.yml"| head -n 1)"
  if [ -n "${CORE_EXTENSION_FILE}" ]; then
    RESULT=$(grep -E "^\s*${EXTENSION_VALUE}:" "${CORE_EXTENSION_FILE}")
  fi
  [ -n "${RESULT}" ]
}

# Return JSON of composer patches, if any.
function composer_patch_json {
  # look for `extra.patches` or `extra.composer-patches.patches` in composer.json
  PATCHES_JSON=$(jq -c '.extra.patches // .extra["composer-patches"].patches // {}' "${COMPOSER_JSON_FILE}")
  # If empty, look for `extra.patches-file` or `extra.composer-patches.patches-file` and read that file.
  if [ "${PATCHES_JSON}" == "{}" ]; then
    PATCHES_FILE=$(jq -r '.extra["patches-file"] // .extra["composer-patches"]["patches-file"] // ""' "${COMPOSER_JSON_FILE}")
    if [ -n "${PATCHES_FILE}" ] && [ -f "${APP_ROOT}/${PATCHES_FILE}" ]; then
      PATCHES_JSON=$(jq -c '.patches' "${APP_ROOT}/${PATCHES_FILE}")
    fi
  fi
  echo "${PATCHES_JSON}"
}

# Read operations into a bash array
readarray -t OPERATIONS < <(echo "${JSON_INPUT}" | jq -c '.operations[]')

# Run all the operations sequentially.
for operation in "${OPERATIONS[@]}"; do
  ACTION=$(echo "${operation}" | jq -r '.action')
  MATCH=$(echo "${operation}" | jq -r '.match // ""')
  MATCH_INVERSE=$(echo "${operation}" | jq -r '.matchInverse // ""')
  MATCH_LOCK=$(echo "${operation}" | jq -r '.matchLock // ""')
  MATCH_LOCK_INVERSE=$(echo "${operation}" | jq -r '.matchLockInverse // ""')
  MATCH_NAME=$(echo "${operation}" | jq -r '.matchName // ""')
  MATCH_NAME_INVERSE=$(echo "${operation}" | jq -r '.matchNameInverse // ""')
  MATCH_FRONTEND=$(echo "${operation}" | jq -r '.matchFrontend // ""')
  MATCH_FRONTEND_INVERSE=$(echo "${operation}" | jq -r '.matchFrontendInverse // ""')
  MATCH_EXTENSION=$(echo "${operation}" | jq -r '.matchExtension // ""')
  MATCH_EXTENSION_INVERSE=$(echo "${operation}" | jq -r '.matchExtensionInverse // ""')

  echo -e "---------------------------------------------------"
  echo -e "\tRunning action: ${ACTION}"
  echo -e "---------------------------------------------------"

  # Check if operation matches composer requirements.
  if [ -n "${MATCH}" ] && ! package_required "${MATCH}"; then
    echo "Didn't match \"${MATCH}\" in composer.json. Skipping operation."
    continue
  fi

  # Check if operation doesn't match composer requirements.
  if [ -n "${MATCH_INVERSE}" ] && package_required "${MATCH_INVERSE}"; then
    echo "Matched \"${MATCH_INVERSE}\" in composer.json. Skipping operation."
    continue
  fi

  # Check if operation matches composer requirements.
  if [ -n "${MATCH_LOCK}" ] && ! package_installed "${MATCH_LOCK}"; then
    echo "Didn't match \"${MATCH_LOCK}\" in composer.lock. Skipping operation."
    continue
  fi

  # Check if operation doesn't match composer requirements.
  if [ -n "${MATCH_LOCK_INVERSE}" ] && package_installed "${MATCH_LOCK_INVERSE}"; then
    echo "Matched \"${MATCH_LOCK_INVERSE}\" in composer.lock. Skipping operation."
    continue
  fi

  # Check if operation matches composer project name.
  if [ -n "${MATCH_NAME}" ] && ! name_matches "${MATCH_NAME}"; then
    echo "Didn't match \"${MATCH_NAME}\" name in composer.json. Skipping operation."
    continue
  fi

  # Check if operation doesn't match composer project name.
  if [ -n "${MATCH_NAME_INVERSE}" ] && name_matches "${MATCH_NAME_INVERSE}"; then
    echo "Matched \"${MATCH_NAME_INVERSE}\" name in composer.json. Skipping operation."
    continue
  fi

  # Check if operation matches the frontend dependencies.
  if [ -n "${MATCH_FRONTEND}" ] && ! frontend_package_required "${MATCH_FRONTEND}"; then
    echo "Didn't match \"${MATCH_FRONTEND}\" in package.json. Skipping operation."
    continue
  fi

  # Check if operation doesn't match the frontend dependencies.
  if [ -n "${MATCH_FRONTEND_INVERSE}" ] && frontend_package_required "${MATCH_FRONTEND_INVERSE}"; then
    echo "Matched \"${MATCH_FRONTEND_INVERSE}\" in package.json. Skipping operation."
    continue
  fi

  # Check if operation matches installed drupal extensions.
  if [ -n "${MATCH_EXTENSION}" ] && ! drupal_extension_installed "${MATCH_EXTENSION}"; then
    echo "Didn't match \"${MATCH_EXTENSION}\" in core.extension.yml. Skipping operation."
    continue
  fi

  # Check if operation doesn't match installed drupal extensions.
  if [ -n "${MATCH_EXTENSION_INVERSE}" ] && drupal_extension_installed "${MATCH_EXTENSION_INVERSE}"; then
    echo "Matched \"${MATCH_EXTENSION_INVERSE}\" in core.extension.yml. Skipping operation."
    continue
  fi

  # Parse OPTIONS into an array to preserve arguments with spaces
  OPTIONS_STRING=$(echo "${operation}" | jq -r '.options // ""')
  if echo "${operation}" | jq -e '.options | type == "array"' > /dev/null; then
    readarray -t OPTIONS_ARRAY < <(echo "${operation}" | jq -r '.options[]')
  elif [[ -n "${OPTIONS_STRING}" ]]; then
    read -ra OPTIONS_ARRAY <<< "$OPTIONS_STRING"
  else
    OPTIONS_ARRAY=()
  fi

  # Parse DATA into an array to preserve each item separately (handles spaces in items)
  DATA_INPUT=$(echo "${operation}" | jq '.data')
  if [[ -n "${DATA_INPUT}" ]] && [[ "${DATA_INPUT}" != "null" ]]; then
    if echo "${DATA_INPUT}" | jq -e 'type=="array"' > /dev/null; then
      # Convert JSON array to bash array, one element per line
      readarray -t DATA_ARRAY < <(echo "${DATA_INPUT}" | jq -r '.[]')
    else
      # Single value - convert to single-element array
      DATA_ARRAY=("$(echo "${DATA_INPUT}" | jq -r '.')")
    fi
  else
    DATA_ARRAY=()
  fi

  # Strip surrounding double quotes from data elements for backwards compatibility.
  for i in "${!DATA_ARRAY[@]}"; do
    if [[ "${DATA_ARRAY[$i]}" =~ ^\"(.*)\"$ ]]; then
      DATA_ARRAY[$i]="${BASH_REMATCH[1]}"
    fi
  done

  KEY=$(echo "${operation}" | jq -r '.key')

  # Switch to relevant action.
  case "${ACTION}" in
    "remove")
      rsh composer remove "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "require")
      rsh composer require "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "update")
      rsh composer update "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "bump")
      rsh composer bump "${OPTIONS_ARRAY[@]}" "${DATA_ARRAY[@]}" -n -d "${APP_ROOT}"
      ;;
    "bun:add")
      rsh_bun add "${OPTIONS_ARRAY[@]}" "${DATA_ARRAY[@]}"
      ;;
    "bun:remove")
      rsh_bun remove "${OPTIONS_ARRAY[@]}" "${DATA_ARRAY[@]}"
      ;;
    "bun:update")
      rsh_bun update "${OPTIONS_ARRAY[@]}" "${DATA_ARRAY[@]}"
      ;;
    "frontend:patch-remove")
      PATCH_FILES=()
      for PACKAGE in "${DATA_ARRAY[@]}"; do
        # The digit keeps patches of nested packages ("name++nested+1.2.3.patch").
        for FILE in "${FRONTEND_ROOT}/patches/${PACKAGE/\//+}+"[0-9]*.patch; do
          if [ -f "${FILE}" ]; then
            PATCH_FILES+=("${FILE}")
          fi
        done
      done
      if [ ${#PATCH_FILES[@]} -eq 0 ]; then
        echo "No frontend patches found for: ${DATA_ARRAY[*]}"
        continue
      fi
      log_cmd rm -f "${PATCH_FILES[@]}"
      rm -f "${PATCH_FILES[@]}"
      # A plain install leaves the patched files in node_modules.
      rsh_bun install --frozen-lockfile --force
      ;;
    "frontend:schema")
      # Runs on the host, which needs DDEV: the make target runs the download in DDEV itself.
      echo "make frontend-schema"
      make frontend-schema
      ;;
    "icms:update")
      # "make" puts the value into a shell command.
      if [[ ${#DATA_ARRAY[@]} -ne 1 || ! "${DATA_ARRAY[0]}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]]; then
        echo "The action \"icms:update\" needs exactly one ICMS version as data (e.g. \"1.7.4\" or \"1.8.0-rc.1\"). Aborting."
        exit 1
      fi
      log_cmd make update-icms VERSION="${DATA_ARRAY[0]}" COMPOSER_FLAGS=-n DRUSH_FLAGS=-y
      make update-icms VERSION="${DATA_ARRAY[0]}" COMPOSER_FLAGS=-n DRUSH_FLAGS=-y
      ;;
    "config")
      if [[ "${KEY}" =~ "extra."* ]] || [[ "${KEY}" =~ "repositories."* ]]; then
        # For complex configs, use JSON format to preserve structure
        DATA_JSON=$(echo "${operation}" | jq -c '.data')
        rsh composer config "${KEY}" "${OPTIONS_ARRAY[@]}" --json "${DATA_JSON}" -n -d "${APP_ROOT}"
      else
        # For simple configs, pass data array elements
        rsh composer config "${KEY}" "${DATA_ARRAY[@]}" "${OPTIONS_ARRAY[@]}" -n -d "${APP_ROOT}"
      fi
      ;;
    "rector")
      if ! grep -q "palantirnet/drupal-rector" "$COMPOSER_JSON_FILE"; then
        echo "Rector is not present, installing it temporarily."
        rsh composer require --dev palantirnet/drupal-rector -n -d "${APP_ROOT}"
        RECTOR_INSTALLED=true
      fi
      RECTOR_CONFIG="${APP_ROOT}/rector.php"
      if [ ! -f "${RECTOR_CONFIG}" ]; then
        echo "Rector configuration is not present, using default."
        RECTOR_CONFIG=".github/actions/upgrade/rector.php"
      fi
      if [[ ${#DATA_ARRAY[@]} -eq 0 ]]; then
        echo "No path defined. Auto-generating themes and module custom path."
        # Build array from auto-generated paths
        readarray -t DATA_ARRAY < <(git ls-tree -d -r $(git write-tree) --name-only | grep -E '(themes|modules)/custom/[^/]+$')
      fi
      rsh rector process "${DATA_ARRAY[@]}" "${OPTIONS_ARRAY[@]}" --config "${RECTOR_CONFIG}"
      if [ -n "$RECTOR_INSTALLED" ]; then
        rsh composer remove --dev palantirnet/drupal-rector -n -d "${APP_ROOT}"
      fi
      ;;
    "phpcbf")
      RSH_ROOT="${RSH_ROOT}/${APP_ROOT}" rsh phpcbf "${OPTIONS_ARRAY[@]}" "${DATA_ARRAY[@]}" || true
      ;;
    "updatedb")
      rsh_drush_en updatedb "${OPTIONS_ARRAY[@]}" -y
      ;;
    "cache:rebuild")
      rsh drush cache:rebuild
      ;;
    "pm:enable")
      rsh_drush_en pm:enable "${OPTIONS_ARRAY[@]}" -y "${DATA_ARRAY[@]}"
      ;;
    "pm:uninstall")
      rsh drush pm:uninstall "${OPTIONS_ARRAY[@]}" -y "${DATA_ARRAY[@]}"
      ;;
    "theme:enable")
      rsh drush theme:enable "${OPTIONS_ARRAY[@]}" -y "${DATA_ARRAY[@]}"
      ;;
    "theme:uninstall")
      rsh drush theme:uninstall "${OPTIONS_ARRAY[@]}" -y "${DATA_ARRAY[@]}"
      ;;
    "config:export")
      rsh drush config:export -y "${OPTIONS_ARRAY[@]}"
      ;;
    "config:set")
      # Requires at least drush v11
      # Use JSON format to preserve complex data structures
      DATA_JSON=$(echo "${operation}" | jq -c '.data')
      rsh drush config:set -y "${OPTIONS_ARRAY[@]}" --input-format=yaml "${KEY}" ? "${DATA_JSON}"
      ;;
    "project:scaffold")
      rsh composer project:scaffold -n "${OPTIONS_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "drupal:scaffold")
      rsh composer drupal:scaffold -n "${OPTIONS_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "patch-add")
      require_patches_cli
      # DATA_ARRAY is already properly populated from JSON parsing above
      rsh composer patch-add "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "patch-remove")
      require_patches_cli
      # DATA_ARRAY is already properly populated from JSON parsing above
      rsh composer patch-remove "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "patch-remove-all")
      if grep -q "szeidler/composer-patches-cli" "$COMPOSER_JSON_FILE"; then
        if [ ${#DATA_ARRAY[@]} -eq 1 ]; then
          composer_patch_json=$(composer_patch_json)
          mapfile -t PATCH_NAMES < <(echo "${composer_patch_json}" | jq -r '."'"${DATA_ARRAY[0]}"'" | keys[]')
          if [ ${#PATCH_NAMES[@]} -eq 0 ]; then
            echo "No patches found for package: ${DATA_ARRAY[0]}"
            continue
          fi
          for PATCH_NAME in "${PATCH_NAMES[@]}"; do
            rsh composer patch-remove "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[0]}" "${PATCH_NAME}" -d "${APP_ROOT}"
          done
          continue
        else
          echo "Warning: patch-remove-all action does not support multiple data arguments. Skipping."
        fi
      else
        echo "Warning: missing \"szeidler/composer-patches-cli\" package for patch CLI."
      fi
      ;;
    "patch-remote-to-local")
      require_patches_cli
      rsh composer patch-remote-to-local "${OPTIONS_ARRAY[@]}" -n "${DATA_ARRAY[@]}" -d "${APP_ROOT}"
      ;;
    "patch-migrate-config")
      require_patches_cli
      rsh composer patch-migrate-config "${OPTIONS_ARRAY[@]}" -n -d "${APP_ROOT}"
      ;;
    "commit")
      # For commit, DATA contains the commit message which should be a single string
      # Join DATA_ARRAY if it has multiple elements (shouldn't normally happen)
      COMMIT_MSG="${DATA_ARRAY[*]}"
      echo "git add . && git commit ${OPTIONS_ARRAY[@]} -m \"${COMMIT_MSG}\" || true"
      git add . && git commit "${OPTIONS_ARRAY[@]}" -m "${COMMIT_MSG}" || true
      ;;
    "reboot")
      echo "ddev restart"
      ddev restart
      ;;
    *)
      echo "Unsupported action: ${ACTION}"
      exit 1
      ;;
  esac

done

echo "Successfully finished upgrade operations."
