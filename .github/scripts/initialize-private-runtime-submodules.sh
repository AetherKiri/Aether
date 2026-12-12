#!/usr/bin/env bash
set -euo pipefail

: "${AETHER_INTERNAL_DEPLOY_KEY:?Missing AetherInternal CI deploy key}"
: "${AETHER_NEXAS_DEPLOY_KEY:?Missing AetherNeXAS CI deploy key}"
: "${AETHER_SOFTPAL_DEPLOY_KEY:?Missing AetherSoftPal CI deploy key}"
: "${AETHER_EXHIBIT_DEPLOY_KEY:?Missing AetherExHIBIT CI deploy key}"
: "${AETHER_LEAFTTT_DEPLOY_KEY:?Missing AetherLeafTtt CI deploy key}"
: "${AETHER_ELIQ_DEPLOY_KEY:?Missing AetherELIQ CI deploy key}"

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
write_deploy_key internal "$AETHER_INTERNAL_DEPLOY_KEY"
write_deploy_key nexas "$AETHER_NEXAS_DEPLOY_KEY"
write_deploy_key softpal "$AETHER_SOFTPAL_DEPLOY_KEY"
write_deploy_key leafttt "$AETHER_LEAFTTT_DEPLOY_KEY"
write_deploy_key exhibit "$AETHER_EXHIBIT_DEPLOY_KEY"
write_deploy_key eliq "$AETHER_ELIQ_DEPLOY_KEY"

# Hosted runners may be challenged when fetching public submodules. Use the
# workflow's read-only HTTPS token for GitHub without storing it in a checkout.
checkout_git=(git)
if [[ -n "${GH_TOKEN:-}" ]]; then
    checkout_git+=(-c 'credential.https://github.com.helper=!gh auth git-credential')
fi

# GitHub associates each deploy key with one private repository. The existing
# key fetches the remaining runtimes. Each additional private repo has its own key.
export GIT_SSH_COMMAND="ssh -i $key_dir/internal -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
# Use the public mirror transport for the SSH URL pinned for local development.
git config --local submodule.packages/ReMajiro.url https://github.com/AetherKiri/ReMajiro.git
"${checkout_git[@]}" submodule update --init --recursive --depth 1 \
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

export GIT_SSH_COMMAND="ssh -i $key_dir/softpal -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
"${checkout_git[@]}" submodule update --init --depth 1 packages/AetherSoftPal

export GIT_SSH_COMMAND="ssh -i $key_dir/leafttt -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
"${checkout_git[@]}" submodule update --init --recursive --depth 1 packages/AetherLeafTtt

export GIT_SSH_COMMAND="ssh -i $key_dir/exhibit -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
"${checkout_git[@]}" submodule update --init --recursive --depth 1 packages/AetherExHIBIT
test -f packages/AetherExHIBIT/integrations/aether/CMakeLists.txt
test "$(git -C packages/AetherExHIBIT rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherExHIBIT)"

export GIT_SSH_COMMAND="ssh -i $key_dir/nexas -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
git submodule update --init --depth 1 packages/AetherNeXAS
test "$(git -C packages/AetherNeXAS rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherNeXAS)"

if [[ -n "${AETHER_LUCA_DEPLOY_KEY:-}" ]]; then
    write_deploy_key luca "$AETHER_LUCA_DEPLOY_KEY"
    GIT_SSH_COMMAND="ssh -i $key_dir/luca -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
        git submodule update --init --depth 1 packages/AetherLuca
    test "$(git -C packages/AetherLuca rev-parse HEAD)" = "$(git rev-parse HEAD:packages/AetherLuca)"
fi

GIT_SSH_COMMAND="ssh -i $key_dir/eliq -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
    git submodule update --init --recursive --depth 1 packages/AetherELIQ

if [[ "${AETHER_INIT_UNITY:-1}" == 1 ]]; then
    unity_key="$key_dir/internal"
    if [[ -n "${AETHER_UNITY_DEPLOY_KEY:-}" ]]; then
        write_deploy_key unity "$AETHER_UNITY_DEPLOY_KEY"
        unity_key="$key_dir/unity"
    fi
    GIT_SSH_COMMAND="ssh -i $unity_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
        "${checkout_git[@]}" submodule update --init --recursive --depth 1 packages/AetherUnity || {
        echo "CI needs read access to AetherUnity. Configure AETHER_UNITY_DEPLOY_KEY if the shared key lacks access." >&2
        exit 1
    }
fi
