# The Debian bookworm image that ci/system runs tests/container in: the disk tools of the Debian
# release that Raspberry Pi OS 12 is based on, upgraded to the current security updates at build
# time. The runs of integration.bats, wholerun.bats and nights.bats are privileged so that they
# can attach loop devices. The base image is pinned by digest; Dependabot proposes updates.
FROM debian:bookworm@sha256:1d04200c2ece1d4d75a2a6f8e11ebce7d86a2ae28b34bb2c9cbb3ee9f4953e75

# procps gives bats the ps its per-test timeout needs.
RUN apt-get -o Acquire::Retries=3 update \
    && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 upgrade -y \
    && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        dosfstools e2fsprogs fdisk gdisk mount procps rsync util-linux \
    && rm -rf /var/lib/apt/lists/*

# The container suites change loop devices and mounts, so they run only where this is set.
ENV IB_CONTAINER=1
WORKDIR /src
