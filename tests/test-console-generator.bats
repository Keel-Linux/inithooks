#!/usr/bin/env bats
# Tests for bin/inithooks-console-generator: in a container with no
# /dev/tty1, inithooks.service runs on /dev/console (inithooks#77).
#
# An Incus container with the defaults (lxc.tty.max = 0) has no /dev/tty1,
# only /dev/console and /dev/tty. inithooks.service set up its standard
# input on TTYPath=/dev/tty1 and failed at once (208/STDIN): the first boot
# did not run, a preseeded one included, and the node was degraded.
#
# The generator runs as systemd runs a generator: with the output directory
# as its first argument. The device directory is a scratch directory
# (INITHOOKS_DEV), and SYSTEMD_VIRTUALIZATION is set as systemd sets it for
# generators; systemd-detect-virt is a stub for when it is not set.
#
# Refutations are written "run ! cmd", never a bare "! cmd": bash does not
# apply errexit to a negated command, so a bare one asserts nothing.

bats_require_minimum_version 1.5.0

load helpers

REPO=$BATS_TEST_DIRNAME/..
GENERATOR=$REPO/bin/inithooks-console-generator

setup() {
    setup_stubs
    stub systemd-detect-virt "exit 1"
    export INITHOOKS_DEV=$BATS_TEST_TMPDIR/dev
    mkdir -p "$INITHOOKS_DEV"
    touch "$INITHOOKS_DEV/console" "$INITHOOKS_DEV/tty"
    OUT=$BATS_TEST_TMPDIR/generator
    mkdir -p "$OUT" "$BATS_TEST_TMPDIR/early" "$BATS_TEST_TMPDIR/late"
    DROPIN=$OUT/inithooks.service.d/50-inithooks-console.conf
    unset SYSTEMD_VIRTUALIZATION
}

generate() {
    run "$GENERATOR" "$OUT" "$BATS_TEST_TMPDIR/early" "$BATS_TEST_TMPDIR/late"
}

# key SECTION KEY: the values of KEY in SECTION of the drop-in, one a line
key() {
    awk -v want="[$1]" -v key="$2=" '
        /^\[/ { section = $0; next }
        section == want && index($0, key) == 1 { print substr($0, length(key) + 1) }
    ' "$DROPIN"
}

@test "Incus defaults: no tty1 in a container, inithooks runs on /dev/console" {
    export SYSTEMD_VIRTUALIZATION=container:lxc

    generate

    [ "$status" -eq 0 ]
    [ -f "$DROPIN" ]
    [ "$(key Service TTYPath)" = /dev/console ]
}

@test "on /dev/console, inithooks stops the console getty and starts after it" {
    # as getty@tty1 for tty1: agetty and the first boot screens must not
    # share the console
    export SYSTEMD_VIRTUALIZATION=container:lxc

    generate

    [ "$(key Unit Conflicts)" = console-getty.service ]
    [ "$(key Unit After)" = console-getty.service ]
}

@test "Proxmox LXC: a container with tty1 gets no drop-in" {
    export SYSTEMD_VIRTUALIZATION=container:lxc
    touch "$INITHOOKS_DEV/tty1"

    generate

    [ "$status" -eq 0 ]
    [ ! -e "$OUT/inithooks.service.d" ]
}

@test "lxc.tty.max = 2: a link tty1 -> lxc/tty1 is a tty1, no drop-in" {
    export SYSTEMD_VIRTUALIZATION=container:lxc
    mkdir "$INITHOOKS_DEV/lxc"
    touch "$INITHOOKS_DEV/lxc/tty1"
    ln -s lxc/tty1 "$INITHOOKS_DEV/tty1"

    generate

    [ "$status" -eq 0 ]
    [ ! -e "$OUT/inithooks.service.d" ]
}

@test "a VM gets no drop-in, also with no tty1" {
    # a VM keeps tty1, as before; the generator never moves it
    export SYSTEMD_VIRTUALIZATION=vm:kvm

    generate

    [ "$status" -eq 0 ]
    [ ! -e "$OUT/inithooks.service.d" ]
    [ -z "$(calls systemd-detect-virt)" ]
}

@test "bare metal (no virtualization) gets no drop-in" {
    export SYSTEMD_VIRTUALIZATION=none

    generate

    [ "$status" -eq 0 ]
    [ ! -e "$OUT/inithooks.service.d" ]
}

@test "with no SYSTEMD_VIRTUALIZATION, systemd-detect-virt finds the container" {
    stub systemd-detect-virt "exit 0"

    generate

    [ "$status" -eq 0 ]
    grep -qx -- '--container --quiet' <<< "$(calls systemd-detect-virt)"
    [ "$(key Service TTYPath)" = /dev/console ]
}

@test "with no SYSTEMD_VIRTUALIZATION, not a container: no drop-in" {
    generate

    [ "$status" -eq 0 ]
    [ -n "$(calls systemd-detect-virt)" ]
    [ ! -e "$OUT/inithooks.service.d" ]
}

@test "no tty1 and no console: inithooks runs with no terminal, not failed" {
    # a preseeded first boot completes; lib/console.sh finds "there is no
    # terminal" and nothing is asked. What the hooks print goes to the
    # inithooks log, not to the journal (95secupdates prints the upgrade)
    export SYSTEMD_VIRTUALIZATION=container:lxc
    rm "$INITHOOKS_DEV/console"

    generate

    [ "$status" -eq 0 ]
    [ "$(key Service StandardInput)" = null ]
    [ "$(key Service StandardOutput)" = append:/var/log/inithooks.log ]
    [ -z "$(key Service TTYPath)" ]
    [ -z "$(key Unit Conflicts)" ]
}

@test "the drop-in is written again the same on each run" {
    # systemctl daemon-reload runs the generators again
    export SYSTEMD_VIRTUALIZATION=container:lxc
    generate
    cp "$DROPIN" "$BATS_TEST_TMPDIR/first"

    generate

    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/first" "$DROPIN"
}

@test "with no output directory the generator fails and says why" {
    export SYSTEMD_VIRTUALIZATION=container:lxc

    run "$GENERATOR"

    [ "$status" -ne 0 ]
    [[ "$output" == *"usage"* ]]
}

@test "an output directory that cannot be written fails the generator" {
    export SYSTEMD_VIRTUALIZATION=container:lxc
    OUT=$BATS_TEST_TMPDIR/file
    touch "$OUT"

    generate

    [ "$status" -ne 0 ]
}
