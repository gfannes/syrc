# SYRC on Windows

Build with `zig build`. The Windows file scan reads the read-only attribute
directly to work around the Zig 0.17.1 standard library issue, so the Zig
installation can be used as-is.

See [Run SYRC in the background](service/README.md#windows-with-task-scheduler)
for the Task Scheduler setup.
