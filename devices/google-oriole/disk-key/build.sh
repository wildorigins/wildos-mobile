#!/usr/bin/env bash
# Builds km-seal, the disk key prototype (docs/disk-key-design.md, section
# 8), as a static arm64 binary in the Wild OS build container, against
# AOSP's own keymaster message code fetched at the pinned commits below.
# Then builds the host test (the same protocol code against a fake TA) for
# x86_64 and for arm64, and runs both, the arm64 one under qemu.
#
#   devices/google-oriole/disk-key/build.sh [out-dir]   (default: out/)
#
# AOSP sources, all Apache License 2.0. Their notices are copied next to
# the binary as km-seal.NOTICE; the fetched files keep their headers.
#
#   platform/system/keymaster      cabf20e824b15ea48a95f770ada21777c1e32d8e  2025-03-19
#       include/keymaster, android_keymaster/{android_keymaster_messages,
#       authorization_set, serializable, android_keymaster_utils,
#       keymaster_tags, logger}.cpp
#   platform/hardware/libhardware  7e08958a6cbe2b02c9d80a66fba68fd8a864d73d  2025-03-17
#       include_all/hardware (keymaster_defs.h, hw_auth_token.h)
#   trusty/app/keymaster           21232396125c630f27e94fb9362d254a05195ae3  2025-02-25
#       ipc/keymaster_ipc.h (command numbers, as the TA dispatches them),
#       trusty_keymaster_messages.h (SetBootParamsRequest)
#   platform/system/core           a3b721a32242006b59cb12bd62c9133632af3a2d  2025-03-26
#       trusty/keymaster (Google's HAL; only the test reads it, to check
#       the command numbers against what the HAL sends)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/out}
mkdir -p "$out" "$here/aosp"

# Git for Windows would otherwise rewrite the container paths below.
export MSYS_NO_PATHCONV=1

docker run --rm -v "$here:/src" -v "$out:/out" -u "$(id -u):$(id -g)" -e HOME=/tmp \
    wildos-mobile-build:dev bash -euo pipefail -c '
        git config --global --add safe.directory "*"
        git config --global advice.detachedHead false

        fetch() {
            local dir=/src/aosp/$1 url=https://android.googlesource.com/$2 commit=$3
            shift 3
            if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ]; then
                return
            fi
            rm -rf "$dir"
            git init -q "$dir"
            git -C "$dir" remote add origin "$url"
            git -C "$dir" fetch -q --depth 1 --filter=blob:none origin "$commit"
            if [ $# -gt 0 ]; then
                git -C "$dir" sparse-checkout set "$@"
            fi
            git -C "$dir" checkout -q FETCH_HEAD
            [ "$(git -C "$dir" rev-parse HEAD)" = "$commit" ]
        }
        fetch keymaster platform/system/keymaster cabf20e824b15ea48a95f770ada21777c1e32d8e \
            include android_keymaster
        fetch libhardware platform/hardware/libhardware 7e08958a6cbe2b02c9d80a66fba68fd8a864d73d \
            include_all/hardware
        fetch trusty-keymaster trusty/app/keymaster 21232396125c630f27e94fb9362d254a05195ae3
        fetch system-core platform/system/core a3b721a32242006b59cb12bd62c9133632af3a2d \
            trusty/keymaster

        a=/src/aosp
        gen=/tmp/gen
        mkdir -p $gen
        # The error names, straight from the header the codes come from.
        sed -n "s/^ *\(KM_ERROR_[A-Z0-9_]*\) = -\{0,1\}[0-9]* *,.*/X(\1)/p" \
            $a/libhardware/include_all/hardware/keymaster_defs.h > $gen/km-errors.inc
        [ "$(wc -l < $gen/km-errors.inc)" -ge 80 ]

        inc="-I/src -I/src/compat -I$gen -I$a/keymaster/include -I$a/libhardware/include_all
             -I$a/trusty-keymaster"
        aosp_src=""
        for f in android_keymaster_messages authorization_set serializable \
                 android_keymaster_utils keymaster_tags logger; do
            aosp_src="$aosp_src $a/keymaster/android_keymaster/$f.cpp"
        done
        # KEYMASTER_NAME_TAGS only adds StringifyTag, as the AOSP builds do.
        flags="-std=c++17 -O2 -Wall -Wextra -DKEYMASTER_NAME_TAGS"
        # AOSP marks its fallthroughs with a macro that is empty under GCC.
        aosp_flags="-Wno-implicit-fallthrough"

        build() {
            local cxx=$1 obj=$2 extra=
            shift 2
            mkdir -p $obj
            case $obj in */aosp) extra=$aosp_flags ;; esac
            for s in "$@"; do
                $cxx $flags $extra $inc -c -o $obj/$(basename ${s%.cpp}).o $s
            done
        }

        build aarch64-linux-gnu-g++ /tmp/arm64/aosp $aosp_src
        build aarch64-linux-gnu-g++ /tmp/arm64 /src/km-seal.cpp /src/tipc.cpp
        aarch64-linux-gnu-g++ -static -o /out/km-seal \
            /tmp/arm64/km-seal.o /tmp/arm64/tipc.o /tmp/arm64/aosp/*.o
        aarch64-linux-gnu-strip /out/km-seal

        test_inc="-I$a/system-core/trusty/keymaster/include"
        for arch in x86_64 arm64; do
            cxx=g++
            [ $arch = arm64 ] && cxx=aarch64-linux-gnu-g++
            build $cxx /tmp/test-$arch/aosp $aosp_src
            build $cxx /tmp/test-$arch /src/km-seal.cpp /src/test/km-seal-test.cpp
            $cxx $flags $test_inc -c -o /tmp/test-$arch/hal-commands.o /src/test/hal-commands.cpp
            $cxx -static -pthread -o /tmp/test-$arch/km-seal-test /tmp/test-$arch/*.o \
                /tmp/test-$arch/aosp/*.o
        done
        /tmp/test-x86_64/km-seal-test > /out/km-seal-test.x86_64.log 2>&1
        qemu-aarch64-static /tmp/test-arm64/km-seal-test > /out/km-seal-test.arm64.log 2>&1
        tail -n 1 /out/km-seal-test.x86_64.log /out/km-seal-test.arm64.log

        {
            echo "km-seal is linked with code from the Android Open Source Project,"
            echo "Apache License 2.0. Notices of the projects it uses:"
            echo
            echo "== platform/system/keymaster (cabf20e824b15ea48a95f770ada21777c1e32d8e) =="
            cat $a/keymaster/NOTICE
            echo
            echo "== platform/hardware/libhardware (7e08958a6cbe2b02c9d80a66fba68fd8a864d73d) =="
            cat $a/libhardware/NOTICE
            echo
            echo "== trusty/app/keymaster (21232396125c630f27e94fb9362d254a05195ae3) =="
            cat $a/trusty-keymaster/LICENSE
        } > /out/km-seal.NOTICE
    '
ls -l "$out"
