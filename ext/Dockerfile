# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Builds the native library for one architecture and libc. The glibc base is an
# old Debian on purpose: the library then loads on that glibc and every newer one.

ARG BASE=ruby:3.3-bullseye
FROM ${BASE} AS build
RUN if command -v apk >/dev/null; then apk add --no-cache build-base; fi
COPY dash0_process_context.c build.sh /ext/
RUN /ext/build.sh /native

FROM scratch
COPY --from=build /native /
