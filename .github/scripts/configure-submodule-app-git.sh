#!/usr/bin/env bash
# Sources into a short-lived checkout step; nothing is written to Git config.
aether_git_config_append() {
    local i="${GIT_CONFIG_COUNT:-0}"
    export "GIT_CONFIG_KEY_${i}=$1" "GIT_CONFIG_VALUE_${i}=$2"
    export GIT_CONFIG_COUNT="$((i + 1))"
}

configure_submodule_app_git() {
    local plan="$1" token="$2" auth repo original https ignored
    [[ ! -s "$plan" ]] && return 0
    : "${token:?Missing private submodule App token}"
    auth="$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\r\n')"
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        echo "::add-mask::$auth"
    fi
    aether_git_config_append 'http.https://github.com/.extraheader' ''
    while IFS=$'\t' read -r repo original https ignored; do
        if [[ "$original" != "$https" ]]; then
            aether_git_config_append "url.$https.insteadOf" "$original"
        fi
        aether_git_config_append "http.$https.followRedirects" false
        aether_git_config_append "http.$https.extraheader" "Authorization: Basic $auth"
    done < <(cut -f1-3 "$plan" | sort -u)
}
