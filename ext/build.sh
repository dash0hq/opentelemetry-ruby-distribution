#!/bin/sh
# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Compiles the native library for the running Ruby's architecture and libc.
#
# Usage: ext/build.sh <output directory>

set -eu

source_dir="$(dirname "$0")"
config() { ruby -rrbconfig -e 'print RbConfig::CONFIG[ARGV[0]]' "$1"; }

case "$(config host_os)" in
  *musl*) libc=musl ;;
  *) libc=gnu ;;
esac
target="$1/$(config host_cpu)-linux-$libc"
mkdir -p "$target"

# libruby is not linked: the interpreter that loads the library provides the symbols.
${CC:-cc} -shared -fPIC -O2 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden \
  -isystem "$(config rubyhdrdir)" -isystem "$(config rubyarchhdrdir)" \
  "$source_dir/dash0_process_context.c" -o "$target/dash0_process_context.so" -lpthread
${STRIP:-strip} --strip-unneeded "$target/dash0_process_context.so"
echo "$target/dash0_process_context.so"
