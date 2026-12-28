#!/usr/bin/env bash
set -euo pipefail

# Hosted runners may be challenged when fetching public submodules. Use the
# workflow's read-only HTTPS token for GitHub without storing it in a checkout.
checkout_git=(git)
if [[ -n "${GH_TOKEN:-}" ]]; then
    checkout_git+=(-c 'credential.https://github.com.helper=!gh auth git-credential')
fi

# The selected paths use the same App checkout transport as the updater.

app_plan="${SUBMODULE_APP_PLAN:?Missing runtime reader App checkout plan}"
app_token="${SUBMODULE_APP_TOKEN:?Missing runtime reader App Contents token}"
unset SUBMODULE_APP_TOKEN
test -s "$app_plan" || { echo "Runtime reader App checkout plan is empty" >&2; exit 1; }

app_selects() {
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

# Fail before any checkout if a required private repository lost App access.
private_paths=(
    packages/AetherInternal
    packages/AetherSoftPal
    packages/AetherLeafTtt
    packages/AetherExHIBIT
    packages/AetherNeXAS
    packages/AetherELIQ
)
if [[ "${AETHER_INIT_UNITY:-1}" == 1 ]]; then
    private_paths+=(packages/AetherUnity)
fi
for path in "${private_paths[@]}"; do
    if ! app_selects "$path"; then
        printf 'Runtime reader App has no access: %s\n' "$path" >&2
        exit 1
    fi
done

# Preserve the existing HTTPS remotes for public SSH aliases.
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
    packages/AetherShiinaRio \
    packages/AetherLiveMaker \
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
    elif [[ "$path" == packages/AetherCMVS ]]; then
        "${checkout_git[@]}" -c url.https://github.com/.insteadOf=git@github.com: \
            submodule update --init --recursive --depth 1 -- "$path"
    else
        "${checkout_git[@]}" submodule update --init --recursive --depth 1 -- "$path"
    fi
done

app_checkout packages/AetherSoftPal
app_checkout packages/AetherLeafTtt --recursive
app_checkout packages/AetherExHIBIT --recursive
test -f packages/AetherExHIBIT/integrations/aether/CMakeLists.txt
test "$(git -C packages/AetherExHIBIT rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherExHIBIT)"

app_checkout packages/AetherNeXAS
test "$(git -C packages/AetherNeXAS rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherNeXAS)"

if app_selects packages/AetherLuca; then
    app_checkout packages/AetherLuca
fi

app_checkout packages/AetherELIQ --recursive

if [[ "${AETHER_INIT_UNITY:-1}" == 1 ]]; then
    app_checkout packages/AetherUnity --recursive
fi
