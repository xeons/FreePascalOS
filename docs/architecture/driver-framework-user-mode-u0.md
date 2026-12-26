# Driver framework: user-mode drivers, U0 as built

<!-- summary: user-mode drivers stage U0 as built: the driver ABI, request rings, grants and interrupt objects, the relay, driver service and driverhost, libdriver with record and replay, checking and fault injection, the test device, tests and latency, confinement gaps, corrections to the design -->

Status: **built** (stage U0 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section). This note says what exists, how it was tested,
what is still missing for confinement, and where building it changed
the design.

| Stage | State | Where |
|---|---|---|
| **U0** | built: QEMU test and host test pass | `kernel/relay`, `shared/Abi.Drivers.inc`, `shared/DriverRings.pas`, `userland/lib/driver`, `userland/system/driverhost.pas` and `driverservice.pas`, `userland/lib/drivers/relaytest`, `drivers`, `drivertest` |
| U1 to U6 | built: [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md), [U3](driver-framework-user-mode-u3.md), [U4](driver-framework-user-mode-u4.md), [U5](driver-framework-user-mode-u5.md), [U6](driver-framework-user-mode-u6.md) | |

## What exists

- **The ABI**, `shared/Abi.Drivers.inc` (included by
  `Abi.SystemCalls`, so in the C header too), protocol 1.0
  (`DriverProtocolMajor`, `DriverProtocolMinor`,
  `DriverProtocolOldestMajor`): every control message kind of this
  design with its record (`TAbiDriverHello`, `TAbiDriverAddDevice`,
  `TAbiDriverSetupStream`, ...), the ring layout (a 76 KiB section: a
  header with four 64-byte index lines, a submission and a completion
  ring of 64 entries of 64 bytes, a 64 KiB transfer pool),
  `TAbiDriverRingEntry`, the grant and interrupt calls
  (`ControlGrant*`, `ControlInterrupt*`, through
  `CallControlHandleWithData` on the new handle kinds
  `HandleKindDeviceGrant` and `HandleKindInterrupt`), the driver
  service's messages, `/dev/relays` (`ControlRelay*`, `TAbiRelayStatus`,
  the trace records) and the test device's controls.
- **The rings**, `shared/DriverRings.pas`, the same code on both sides:
  one producer and one consumer each, indices that wrap at 2^32, the
  other side's index read once and checked (more than the ring holds
  is a violation, nothing is read past it), entries copied out before
  they are looked at, a Sleeping word per consumer that only the
  consumer writes, full barriers (`mfence`, `dmb ish`).
- **Device grants and interrupt objects** (`Relay.Grants`,
  `Relay.Interrupts`): a grant names the relay; it binds, when
  received, to the one process the driver service reported, and works
  in no other (`ErrorAccessDenied`), nor after it was revoked
  (`ErrorNoDevice`). It describes the device, reads and writes
  registers (1, 2 or 4 bytes, aligned, within the resource) and
  connects interrupt lines. An interrupt object counts what fired
  (the handler masks a level line, counts and queues a deferred call;
  nothing else at interrupt level), signals its event from the
  deferred call, and unmasks on `Acknowledge`. Neither kind can be
  passed in a message, inherited or kept across fork
  (`HandleKindStaysWithProcess`).
- **The relay** (`kernel/relay`): created by whoever owns the device
  with a `TRelayedDevice` (describe, registers, interrupt sources,
  reset, its own class controls), which is the interface a device
  node's binding uses later; it makes the class device at once and a
  worker thread that runs the start (`Relay.Lifecycle`: host start,
  Hello, AddDevice with the grant and the restart record, StartDevice,
  SetupStream, then opens told with OpenClient), the request rings
  (`Relay.Requests`: an outstanding table of 64, the pool in 16 slots of
  4 KiB, deadlines, cancels through `TIoRequest.CancelRoutine`,
  completions checked before use), pings, and recovery
  (`Relay.Recovery`: fence, StopDevice with 1 s if the host still
  answers, end the process, requests sent again to the new instance,
  device reset, reclaim, restart after 1, 2, 4 s, the fourth failure
  in 10 minutes marks the device failed).
- **The control channel's kernel end** is held by the relay only;
  `CreateChannel` makes the pair in the kernel and the host's end
  reaches the host through the driver service's start message. Nothing
  names it, so no process can open it.
- **The driver service** (`/bin/driverservice`,
  `/etc/services/driverservice.service`): connects to the kernel's
  port `drivers` (the kernel keeps only one connection, and only root's),
  starts `/bin/driverhost` as the user `driver` (uid 90) for each
  start request, in a job with the relay's memory limit (64 MiB), with
  `HEAP_CHECKS=pages` under `driver.check=...`, and reports the
  process id.
- **`/bin/driverhost`**: restricts itself (everything but files), loads
  `/lib/drivers/<name>.so`, asks it for its `TDriver`
  (`driver_create`), gives up files altogether (`RestrictAllFiles`),
  then serves with libdriver's dispatcher.
- **libdriver** (`userland/lib/driver`): the device bus (`Driver.Bus`)
  over a grant (`Driver.GrantBus`), recorded (`Driver.Recording`, a
  text format of one event a line) or replayed (`Driver.Replay`: each
  access must be the next recorded one, a divergence names the line);
  `TDriver` (`Driver.Objects`); the request stream (`Driver.Stream`)
  and the host's dispatcher (`Driver.Host`). The bus, object, recording
  and replay units call no kernel and build on the host.
- **The trace ring** (256 entries per relay, off until `drivers trace ID
  on`), **`driver.check=NAME,...|all`** (strict protocol: a violation
  is a failure at once; deadlines a quarter as long; page heap in the
  host) and **`driver.inject=NAME:RULES;...`** (`crash-every=S`,
  `hang-at=hello|add|start|stop|setup|ping|open|close`,
  `request-fail=N`, `interrupt-lose=N`, `interrupt-spurious=N`), also
  set at run time by `drivers inject ID RULES`.
- **The test device** (`Relay.TestDevice`, with `driver.test=on`):
  16 bytes of registers and a level-triggered interrupt line raised in
  software (`ControlRelayTestRaise`, handled by the relay as the
  device); its driver `/lib/drivers/relaytest.so` is the user-mode
  twin of the I/O self test's: reads held until written data or an
  interrupt's value arrives, echo, delay, hold, crash, stall, the
  sandbox probe, and an interrupt count kept in the restart record.
- **`drivers`** (`userland/commands/administration/drivers.pas`):
  list, `trace ID on|off|show`, `restart ID`, `inject ID RULES|clear`,
  `enable ID`, an ID being a relay's number, its device's or its
  driver's name: the subcommands of the Device Manager design's
  `drivers`, which takes this one's place once `/dev/devices` exists.

## Tests and measurements

`make driver-ring-test` (host: the rings with hostile peers, the
header check, version negotiation, pool bounds, a recording read back,
the test driver against a replayed device, a divergence caught, the
test driver's request logic; 55 checks) and `make user-mode-driver-test`
(QEMU: `drivertest`'s 43 checks, which are completion, a read held
until an interrupt, cancel by ending the client, a deadline kept by
the driver and one missed (restart as hung), a crash with the request
sent again and the handle kept, the restart record, the sandbox probe
(all 9 refused), `/dev/relays` and the port refused to `nobody`,
`crash-every=1` under a busy loop (every echo of about 150,000
answered across the crashes), then the drivers listing and trace; and
a second boot with `hang-at=start` under `driver.check=`, marked failed
after three restarts).

Measured (`drivertest`, 2000 echo round trips: a control request from
a program through the relay, the submission ring, the host's wake-up,
the driver, the completion ring and back, touching no hardware), under
KVM on the development machine (4 virtual processors), three runs:
mean 28 to 64 us, median 28 to 59 us, 99th percentile 31 to 93 us,
best 27 to 44 us (the slow run with other builds on the host). That is
within the 200 us the performance budget gives input devices for the
whole hop; U1's harness measures interrupt to event on real machines.

## Confinement: what is missing

Against ["What a host may do"](driver-framework-user-mode.md#what-a-host-may-do):

- There is no dedicated host-creation call. The driver service starts
  the host as an ordinary process as the user `driver`; the host
  restricts itself; the relay checks before it sends the grant that the
  process is a user process, not root (real and effective), with every
  restriction there is (`RestrictionsKnown`), and fails the start
  otherwise. A
  host that restricts itself late gets nothing.
- The root is not an empty directory; `RestrictAllFiles` (new) refuses
  every open, look-up by path and device open, and loading a library;
  `RestrictPortConnections` already keeps the object namespace (ports,
  named events, sections) closed. `RestrictionsAll` keeps its meaning
  (what the browser's content process runs under: all but
  `RestrictAllFiles`); `RestrictionsKnown` is every flag.
- Port connections are all refused; the manifest's named exceptions
  wait for manifests (packaging is not built).
- Standard output and error go to the driver service's log, not to the
  log service with the driver's name as source.
- The job's memory limit applies from just after the process starts
  (`AssignProcessToJob` after `StartProgram`), not from its creation.
- No scheduling class from a manifest; hosts run at normal priority.
- No library signature checks: anything in `/lib/drivers` is loaded.
- One host per device: grouping is not built.

## Design corrections from U0

- **Confinement is checked, not created** (see above): the relay
  verifies the host's credentials and restrictions at the Hello answer
  and refuses the grant otherwise (`FailureNotConfined`); the dedicated
  creation call can come later without a protocol change.
- **A grant binds on receipt** to the process id the driver service
  reported in `DriverServiceHostStarted`; a grant received by any other
  process becomes no handle. Interrupt objects are bound the same way.
- **The restart record is at most 8 KiB** (`DriverRestartRecordBytes`),
  one message, not 64 KiB; it is offered again only to the same
  driver version, and withheld after two starts with it failed.
- **One pool buffer per ring entry** at protocol 1.0; a request with
  more than 4 KiB of data is refused (`ErrorInvalidArgument`).
  Scatter lists wait for streams (U2).
- **OpenClient and CloseClient are not waited for.** The relay gives
  each open its context number (carried by every request) at once and
  tells the driver in order; after a restart it tells the new instance
  of every open again, which is the class configuration replay for the
  test class.
- **Control requests with a record are not relayed** at 1.0 (only
  `Code` and `Argument` travel in the entry); classes that need them
  get pool-carried records in U1.
- **The test class's policy**: requests outstanding at a failure are
  sent again (flagged `DriverEntryReplayed`), as for block devices,
  since the test requests are idempotent; one that passed its deadline
  was already failed with `ErrorTimedOut` and is not; the driver
  treats a replayed crash request as done.
- **Restarts asked for or injected don't count** toward the three in
  10 minutes, and wait 100 ms, not 1 s; so `crash-every` can run for as
  long as a test likes.
- **Requests carry their deadline** in the entry (uptime ms); a driver
  that keeps it completes with `ErrorTimedOut` itself; one that doesn't
  is failed by the relay at the deadline and restarted as hung.
- **Kernel state on `/dev/relays`, policy in the driver service**: the
  list, counters, trace, restart, inject and enable are a kernel device
  (root only), so the `drivers` command works with the service down;
  the service only starts processes.
- **Record and replay** run in libdriver's harness (host tests and
  anything that links libdriver); a confined host can't write a
  recording file, so recording a live host needs a way out (the Dump
  message to the driver service), which is left for U1.
