# ydf

A Linux disk report written in Y. Each physical disk has one heading with
its capacity and model. Each mounted filesystem has one usage bar. A
separate Cloud section shows mounted rclone drives without their remote names.

```text
nvme0n1  3.64 TiB  Example SSD  99% life left  38.33 TB written
  /mnt/mass +4          btrfs   ██░░░░░░░░  19.4%   724 GiB used  2.93 TiB avail

nvme1n1  1.82 TiB  Example SSD  93% life left  12.80 TB written
  /  /home              btrfs   ███▌░░░░░░  35.4%   659 GiB used  1.17 TiB avail

Cloud    5.00 TiB
  /mnt/GDrive           rclone  ░░░░░░░░░░  <0.1%   964 MiB used  5.00 TiB avail
```

## Build and run

Use the sibling Y compiler on Linux x86-64 or AArch64 with procfs, sysfs
and `openat2` support.

```sh
make
./build/ydf
./build/ydf -m       # Expand all paths and backing devices
./build/ydf --local  # Skip rclone entirely
make test
make install         # Install to ~/.local/bin/ydf
```

Override `YCC` or `PREFIX` on the make command line if needed. The static
binary runs without the compiler or root privileges. SSD readings use
`busctl` and UDisks2 for cached NVMe SMART data, falling back to `smartctl`
(also used for SATA SSDs) if installed and allowed to read the device.
Colors follow the terminal and `NO_COLOR`. Use `--ascii` for plain bars and
branches or `--no-color` to disable ANSI styling. Piped output uses both.

## Reading the report

- `+4` means four more mount paths share that filesystem. The shortest
  path appears first. Use `-m` for the complete list.
- SSD life left estimates remaining rated endurance, not time to failure.
  NVMe reports percentage used; ydf subtracts it from 100, stopping at zero.
  TB written counts lifetime host writes in decimal terabytes. A `?` means
  unavailable, including unrecognized vendor-specific SATA counters.
- Filesystem sizes use powers of 1024. The usage percentage is used blocks divided by
  total filesystem blocks. Available space excludes reserved blocks.
  Unmounted disks stay visible. A failed reading never means zero usage.
- The disk list comes from sysfs. Partitions, MD and device-mapper
  devices are traced to their backing disks. Btrfs members are grouped
  using `/sys/fs/btrfs`. A pool spanning disks gets one shared reading.
  Hardware RAID and virtual machines can obscure the underlying disks.
- The report covers mounts visible in `/proc/self/mountinfo` (up to
  8 MiB). A mount is opened with `O_PATH` and symlink traversal disabled.
  Its mount ID is checked before reading filesystem counters. If a path
  fails, ydf tries the other paths for that filesystem.
- Only `fuse.rclone` mounts enter the Cloud section. The mounted filesystem
  supplies the quota and may contact its provider. All cloud readings
  share a 1.2 second wait budget. Run as the mount owner for the best
  chance of seeing quota data. The local mount paths remain visible in
  both views. The CLI never opens rclone configuration or prints the
  remote source field.

Exit status is 0 for a report (including unavailable readings), 1 for a
discovery or output error, and 2 for an unknown option.
