#!/bin/sh
# Runs Unbound in the foreground. Configurations passed with -c run as they are; the shipped one
# gets a thread per usable CPU and IPv6 when the kernel has it, through a file in /dev/shm.
set -eu

for arg in "$@"; do
    case $arg in
        -*c*) exec unbound -d -p "$@" ;;
    esac
done

cpus=$(nproc)
# docker run --cpus sets a quota that nproc does not see
quota=max
if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r quota period </sys/fs/cgroup/cpu.max
elif [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ]; then
    read -r quota </sys/fs/cgroup/cpu/cpu.cfs_quota_us
    read -r period </sys/fs/cgroup/cpu/cpu.cfs_period_us
fi
if [ "$quota" != max ] && [ "$quota" -gt 0 ]; then
    limit=$(((quota + period - 1) / period))
    [ "$limit" -lt "$cpus" ] && cpus=$limit
fi

# The kernel has no /proc/net/if_inet6 when booted with ipv6.disable=1
ipv6=no
[ -e /proc/net/if_inet6 ] && ipv6=yes

# Pods and --ipc share /dev/shm with other processes, so the file goes into a directory of mode 0700
dir=$(mktemp -d /dev/shm/unbound.XXXXXX 2>/dev/null) || dir=
conf=$dir/unbound.conf
if [ -z "$dir" ] || ! {
    echo 'include: "/etc/unbound/unbound.conf"'
    echo 'server:'
    echo "    num-threads: $cpus"
    if [ "$ipv6" = yes ]; then
        echo '    do-ip6: yes'
        echo '    interface: ::0'
    fi
} 2>/dev/null >"$conf"; then
    echo "docker-entrypoint: cannot write to /dev/shm, running /etc/unbound/unbound.conf with one thread and no IPv6" >&2
    exec unbound -d -p "$@"
fi
echo "docker-entrypoint: $cpus threads, IPv6 $ipv6" >&2
exec unbound -d -p -c "$conf" "$@"
