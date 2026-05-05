# Cassandra 4 Offline Installer

This repository contains an offline-first installer for Apache Cassandra 4.1.5 on RHEL 9 systems that use `dnf`.

## Contents

- `install_cassandra4x_ol_rhel.sh`
- `packages/cassandra-4.1.5-1.noarch.rpm`
- `packages/cassandra-tools-4.1.5-1.noarch.rpm`
- `packages/SHA256SUMS`

## Usage

Copy or clone the repository to the target host, then run:

```bash
sudo bash ./install_cassandra4x_ol_rhel.sh
```

The installer now requires the bundled Cassandra RPMs from the local `packages/` directory and does not download Cassandra from the network.

## Prerequisites

- Root or sudo access.
- A local or otherwise reachable system package source for `java-11-openjdk`, unless it is already installed on the host.
- `systemd`, `firewalld` and standard RHEL administration tools available on the target host.

## Notes

- The script resolves bundled RPMs relative to its own location, so it can be started from any working directory.
- Temporary template files are written to `/tmp` and cleaned up automatically when the script exits.
- `packages/SHA256SUMS` contains the expected SHA-256 digests for the bundled RPMs.