#!/usr/bin/env bash
set -euo pipefail

key_dir="$(mktemp -d "${RUNNER_TEMP:-/tmp}/aether-submodules.XXXXXX")"
trap 'rm -rf "$key_dir"' EXIT
chmod 700 "$key_dir"
# Secrets uploaded from Windows may contain CRLF or a UTF-8 BOM. OpenSSH
# requires the original LF-delimited key format, including its final newline.
write_deploy_key() {
    local key_name="$1" key_value="$2"
    printf '%s\n' "$key_value" | tr -d '\r' | sed $'1s/^\xEF\xBB\xBF//' > "$key_dir/$key_name"
    chmod 600 "$key_dir/$key_name"
    if ! ssh-keygen -y -P "" -f "$key_dir/$key_name" > /dev/null 2>&1; then
        echo "Invalid private deploy key: $key_name" >&2
        return 1
    fi
}
# Hosted runners may be challenged when fetching public submodules. Use the
# workflow's read-only HTTPS token for GitHub without storing it in a checkout.
checkout_git=(git)
if [[ -n "${GH_TOKEN:-}" ]]; then
    checkout_git+=(-c 'credential.https://github.com.helper=!gh auth git-credential')
fi

# The selected paths use the same App checkout transport as the updater.
# Keep the legacy SSH route only for paths not covered by the installation.
app_plan="${SUBMODULE_APP_PLAN:-}"
app_token="${SUBMODULE_APP_TOKEN:-}"
unset SUBMODULE_APP_TOKEN
if [[ -n "$app_plan" ]]; then
    test -f "$app_plan"
fi
app_selects() {
    [[ -n "$app_plan" ]] &&
        awk -F '\t' -v path="$1" '$4 == path { found=1 } END { exit !found }' "$app_plan"
}

app_checkout() (
    local path="$1"
    shift
    source "$(dirname "${BASH_SOURCE[0]}")/configure-submodule-app-git.sh"
    # Public GitHub SSH URLs in recursive dependencies may use anonymous HTTPS.
    aether_git_config_append 'url.https://github.com/.insteadOf' 'git@github.com:'
    aether_git_config_append 'url.https://github.com/.insteadOf' 'ssh://git@github.com/'
    configure_submodule_app_git "$app_plan" "$app_token"
    # Never silently use a legacy SSH identity for App-selected checkouts.
    export GIT_SSH_COMMAND='ssh -o BatchMode=yes -o IdentityAgent=none -o IdentityFile=none -o IdentitiesOnly=yes'
    "${checkout_git[@]}" submodule update --init --depth 1 "$@" -- "$path"
    test "$(git -C "$path" rev-parse HEAD)" = "$(git rev-parse "HEAD:$path")"
    printf 'Runtime checkout verified (App): %s\n' "$path"
)

legacy_checkout() (
    local key="$1" path="$2"
    shift 2
    export GIT_SSH_COMMAND="ssh -i $key_dir/$key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
    "${checkout_git[@]}" submodule update --init --depth 1 "$@" -- "$path"
)

legacy_key() {
    local name="$1" value="$2"
    : "${value:?Missing legacy CI deploy key: $name}"
    if [[ ! -f "$key_dir/$name" ]]; then
        write_deploy_key "$name" "$value"
    fi
}

checkout_runtime() {
    local path="$1" key="$2" value="$3"
    shift 3
    if app_selects "$path"; then
        app_checkout "$path" "$@"
    else
        legacy_key "$key" "$value"
        printf 'Runtime checkout using legacy SSH: %s\n' "$path"
        legacy_checkout "$key" "$path" "$@"
    fi
}

# Public SSH aliases keep their existing transport behavior.
# Reject a malformed required first key before any Git operation.
if ! app_selects packages/AetherInternal; then
    legacy_key internal "${AETHER_INTERNAL_DEPLOY_KEY:-}"
fi
git config --local submodule.packages/ReMajiro.url https://github.com/AetherKiri/ReMajiro.git
for path in \
    packages/AetherInternal \
    packages/AetherKrkr \
    packages/AetherArtemis \
    packages/AetherMAGES \
    packages/AetherN2System \
    packages/AetherMinori \
    packages/AetherCMVS \
    packages/AetherSystemNNN \
    packages/AetherEntisGLS \
    packages/AetherUnzip \
    packages/AetherSiglus \
    packages/ReMajiro \
    packages/AetherONScripterYuri \
    packages/psdfile \
    packages/ruffle \
    packages/AetherSystem4 \
    packages/AetherSystem35 \
    packages/AetherSystem3 \
    packages/rfvp \
    packages/tjs2Decompiler
do
    if app_selects "$path"; then
        app_checkout "$path" --recursive
    elif [[ "$path" == packages/AetherInternal ]]; then
        checkout_runtime "$path" internal "${AETHER_INTERNAL_DEPLOY_KEY:-}" --recursive
    elif [[ "$path" == packages/AetherCMVS ]]; then
        # This public repository used the Internal key only because its URI is SSH.
        # Let it build without that key when the private Internal checkout uses the App.
        "${checkout_git[@]}" -c url.https://github.com/.insteadOf=git@github.com: \
            submodule update --init --recursive --depth 1 -- "$path"
    else
        "${checkout_git[@]}" submodule update --init --recursive --depth 1 -- "$path"
    fi
done

checkout_runtime packages/AetherSoftPal softpal "${AETHER_SOFTPAL_DEPLOY_KEY:-}"
checkout_runtime packages/AetherLeafTtt leafttt "${AETHER_LEAFTTT_DEPLOY_KEY:-}" --recursive
checkout_runtime packages/AetherExHIBIT exhibit "${AETHER_EXHIBIT_DEPLOY_KEY:-}" --recursive
test -f packages/AetherExHIBIT/integrations/aether/CMakeLists.txt
test "$(git -C packages/AetherExHIBIT rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherExHIBIT)"

checkout_runtime packages/AetherNeXAS nexas "${AETHER_NEXAS_DEPLOY_KEY:-}"
test "$(git -C packages/AetherNeXAS rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherNeXAS)"

checkout_runtime packages/AetherELIQ eliq "${AETHER_ELIQ_DEPLOY_KEY:-}" --recursive

if [[ "${AETHER_INIT_UNITY:-1}" == 1 ]]; then
    if [[ -n "${AETHER_UNITY_DEPLOY_KEY:-}" ]]; then
        checkout_runtime packages/AetherUnity unity "$AETHER_UNITY_DEPLOY_KEY" --recursive
    else
        checkout_runtime packages/AetherUnity internal "${AETHER_INTERNAL_DEPLOY_KEY:-}" --recursive
    fi
fi
