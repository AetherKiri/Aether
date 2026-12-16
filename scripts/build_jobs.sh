#!/usr/bin/env bash
# Shared by the Bash build entry points, including Bash 3.2 on macOS.

aether_positive_job_count() {
    [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

# Print the tightest CPU and remaining-memory bounds in the current cgroup
# and its parents. Values of zero mean that no relevant bound was readable.
aether_linux_cgroup_limits() {
    local root="$1" group="$2" cpu=0 bytes=0 dir quota period max used value
    dir="${root}${group%/}"
    while :; do
        if [[ -r "$dir/cpu.max" ]] && read -r quota period < "$dir/cpu.max" &&
           aether_positive_job_count "$quota" && aether_positive_job_count "$period"; then
            value=$((quota / period))
            if (( value < 1 )); then value=1; fi
            if (( cpu == 0 || value < cpu )); then cpu="$value"; fi
        fi
        if [[ -r "$dir/memory.max" && -r "$dir/memory.current" ]] &&
           read -r max < "$dir/memory.max" && read -r used < "$dir/memory.current" &&
           [[ "$max" =~ ^[0-9]+$ && "$used" =~ ^[0-9]+$ ]]; then
            value=$((max - used))
            if (( value < 1 )); then value=1; fi
            if (( bytes == 0 || value < bytes )); then bytes="$value"; fi
        fi
        if [[ "$dir" == "$root" ]]; then break; fi
        dir="${dir%/*}"
    done
    printf '%s %s\n' "$cpu" "$bytes"
}

aether_build_jobs() {
    if [[ -n "${JOBS:-}" ]]; then
        if ! aether_positive_job_count "$JOBS"; then
            printf 'Error: JOBS / --jobs must be a positive integer (got %s).\n' "$JOBS" >&2
            return 1
        fi
        printf '%s\n' "$JOBS"
        return
    fi

    local cpu="" memory_kib="" group="" quota_cpu=0 cgroup_bytes=0 bytes="" slots
    case "$(uname -s)" in
        Darwin)
            cpu="$(sysctl -n hw.logicalcpu 2>/dev/null || :)"
            bytes="$(sysctl -n hw.memsize 2>/dev/null || :)"
            if aether_positive_job_count "$bytes"; then
                # Leave 2 GiB for macOS and other work. Total RAM is only
                # a budget, not a measurement of current free RAM.
                memory_kib=$((bytes / 1024 - 2097152))
            fi
            ;;
        Linux)
            # nproc accounts for processor affinity. Ignore OpenMP limits
            # intended for programs other than the build.
            cpu="$(unset OMP_NUM_THREADS OMP_THREAD_LIMIT; nproc 2>/dev/null || :)"
            memory_kib="$(awk '/^MemAvailable:/ {print $2; exit}' /proc/meminfo 2>/dev/null || :)"
            group="$(awk -F: '$1 == 0 && $2 == "" {sub(/^[^:]*:[^:]*:/, ""); print; exit}' /proc/self/cgroup 2>/dev/null || :)"
            if [[ "$group" == /* && "$group" != */../* && "$group" != */.. ]] &&
               [[ -d /sys/fs/cgroup ]]; then
                read -r quota_cpu cgroup_bytes < <(aether_linux_cgroup_limits /sys/fs/cgroup "$group")
            fi
            ;;
        MINGW*|MSYS*|CYGWIN*|Windows_NT)
            cpu="${NUMBER_OF_PROCESSORS:-}"
            # FreePhysicalMemory is in KiB. Strip CR on Windows.
            memory_kib="$(powershell.exe -NoProfile -NonInteractive -Command \
                '(Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory' 2>/dev/null | tr -d '\r' || :)"
            ;;
    esac
    if ! aether_positive_job_count "$cpu"; then
        cpu="$(getconf _NPROCESSORS_ONLN 2>/dev/null || :)"
    fi
    if ! aether_positive_job_count "$cpu"; then cpu=1; fi
    if (( quota_cpu > 0 && quota_cpu < cpu )); then cpu="$quota_cpu"; fi

    # Allow roughly 2 GiB per simultaneous compile when RAM is known.
    if (( cgroup_bytes > 0 )); then
        if [[ ! "$memory_kib" =~ ^[0-9]+$ ]] || (( cgroup_bytes / 1024 < memory_kib )); then
            memory_kib=$((cgroup_bytes / 1024))
        fi
    fi
    if [[ "$memory_kib" =~ ^-?[0-9]+$ ]]; then
        slots=$((memory_kib / 2097152))
        if (( slots < 1 )); then slots=1; fi
        if (( slots < cpu )); then cpu="$slots"; fi
    fi
    printf '%s\n' "$cpu"
}
