# Driver framework: user-mode drivers, U4 as built

<!-- summary: user-mode drivers stage U4 as built: protocol 1.4 (1.7: chips of several addresses), I2C device grants (transfers and SMBus to the device's own address through the bus ring), GPIO lines and interrupts, ACPI methods, _DSM functions, power and notifications, HID collection grants, Intel's SMBus host (i801), at24 in user mode, the dual-mode hid-sensor-hub and the sensors class relay, the GPIO simulator and the virtual sensor hub, tests, what to try on the laptops, corrections to the design -->

Status: **built** (stage U4 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U2](driver-framework-user-mode-u2.md)
(U3, USB serial, printing and the rest, is built beside it). This note
says what exists, how it was tested, and where building it changed the
design.

| Stage | State | Where |
|---|---|---|
| U0 to U2 | built | [U0](driver-framework-user-mode-u0.md), [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md) |
| **U4** | built: host tests and the QEMU test pass; at24 reads QEMU's EEPROM through the i801 SMBus host in user mode, also while crashing every 2 s; i2ctest reaches every grant kind on the SSDT's test device; the virtual sensor hub's light sensor runs through hid-sensor-hub in both modes; the Framework 16's sensor hub untested in user mode | `kernel/relay` (`Relay.I2cDevices`, `Relay.I2cPolicy`, `Relay.AcpiGrant`, `Relay.AcpiCalls`, `Relay.PlatformGrants`, `Relay.HidCollections`, `Relay.SensorClass`, `Relay.VirtualHidSensor`), `kernel/io` (`Io.I2cSmbus`, `Io.HidFunctions`, GPIO outputs in `Io.GpioControllers`), `kernel/drivers/i2c` (`Drivers.I801Smbus*`), `kernel/drivers/gpio/Drivers.GpioSimulator.pas`, `kernel/drivers/hid` (`Drivers.HidSensorHub`, i2c-hid's sensor hub sub-node), `userland/lib/driver` (`Driver.I2cBus`, `Driver.GrantI2cBus`, `Driver.I2cReplay`, `Driver.HidBus`, `Driver.GrantHidBus`), `userland/lib/drivers/{at24,i2ctest,hid-sensor-hub}` |
| U5 | built: [U5 as built](driver-framework-user-mode-u5.md) | |
| U6 | built: [U6 as built](driver-framework-user-mode-u6.md) | |

## What exists

- **Protocol 1.4** (`shared/Abi.Drivers.inc`): the bus kinds
  `DriverBusI2cDevice` and `DriverBusHidCollection`, grant calls
  1180 to 1189, 1194 and 1195 (the bus ring of a non-USB grant, I2C and GPIO
  descriptions, GPIO read, write and direction, ACPI evaluation,
  notifications, power, the HID description and report descriptor),
  ring operations `DriverI2cTransfer` and `DriverI2cSmbus`, HID get and
  set report and input reads, the sensor and read-only memory classes
  (`DriverClassSensor`, `DriverClassNvmem`), match texts (I2C ids,
  compatible strings and names) and ACPI policy (methods and `_DSM`
  functions) in the driver index, grant kinds in relay status and
  device bindings. `ErrorNoSuchAddress` (Linux's `-ENXIO`: nobody
  answered) and `ErrorProtocol` are new errors.
- **SMBus on every I2C bus** (`Io.I2cSmbus`): a controller with only
  I2C transfers carries SMBus out as Linux's `i2c_smbus_xfer_emulated`
  does; the bus says its functionality in Linux's `I2C_FUNC_*` bits.
- **Intel's SMBus host** (`Drivers.I801Smbus`, the transactions pure in
  `Drivers.I801SmbusTransactions`): Linux's ID table and features,
  polled transactions (quick, byte, byte data, word data, process call,
  block, I2C block read and write, block process call), the block
  buffer, timeouts with the kill, the ACPI companion's I2C devices as
  nodes. QEMU's q35 has one at 00:1f.3 (`\_SB.PCI0.SFB_`).
- **I2C device grants** (`Relay.I2cDevices`): a user-mode driver's
  index entry with I2C matches registers a late device driver; its
  start binds the I2C node to a relay. Transfers and SMBus go to the
  device's own address only, through the bus ring
  (`Relay.I2cPolicy`: no address or flags in an entry, the size limit,
  what the controller cannot is `ErrorUnsupported`, no bus-wide
  operations or speed changes). Cancel, deadlines and stop are U1's.
- **GPIO lines** (`Io.GpioControllers`, AMD and Intel pins as
  pinctrl-amd and pinctrl-intel): the device's `GpioIo` lines read,
  written and turned around within their `IoRestriction`; its
  `GpioInt` lines as interrupt objects (masked while the host runs,
  as U1's interrupts). Other lines are not reachable.
- **ACPI** (`Relay.AcpiGrant`, `Relay.AcpiCalls`): the methods the
  manifest lists, under the device's own scope; `_DSM` with a listed
  UUID and function (function 0 always); the kernel's methods (`_PSx`,
  `_PRx`, `_ON_`, `_OFF`, `_INI`, `_REG`, `_STA`, `_SxW`, `_SxD`,
  `_EJ0`, `_DSW`) never. Power goes through `ControlGrantSetPower`
  (D0 or D3, the kernel runs `_PS0`/`_PS3`); `Notify` values come as
  an interrupt object and a take call.
- **HID collection grants** (`Io.HidFunctions`, `Relay.HidCollections`):
  i2c-hid hands a sensor hub's collections down as a `hid.sensor-hub`
  function sub-node; its driver, `hid-sensor-hub`, is dual mode. In
  user mode the collection is bound to a relay: get and set report of
  its own report ids only, input reports to posted reads.
- **The sensors class relay** (`Relay.SensorClass`): the driver's
  first event publishes the sensor (`Io.Sensors`, `Io.AmbientLight`);
  the registration is kept across restarts, so a reader of
  `iio:device0` and `powerstat` see no gap but missing samples.
- **Read-only memories** (`DriverClassNvmem`): `/dev/nvmemN`, seekable
  (a new `Seekable` mark on character devices: pread and seeking, as
  Linux's nvmem file); writes are refused by the relay
  (`ErrorReadOnly`), controls other than the size too.
- **libdriver**: `TI2cDeviceBus` (transfers, SMBus and its helpers,
  GPIO, ACPI, notifications, power) over `TGrantI2cBus`, the modelled
  `TModelI2cBus`; `THidCollectionBus` over `TGrantHidBus` (four posted
  input reads), the modelled `TModelHidBus`. Manifests: `bus = "i2c"`
  with `acpi-id`, `compatible`, `name` lists, `[grant]` with
  `acpi-methods` and `dsm = ["UUID/1,2"]`.
- **at24** (`userland/lib/drivers/at24`, Linux's at24 read only): the
  chip table, the access ladder (plain I2C, SMBus I2C block, byte data,
  as regmap-i2c chooses), the 25 ms write timeout retried, MAC and
  serial offsets. Chips of more than one address (Linux's dummy
  clients) claim their other addresses for the grant (protocol 1.7,
  "The leftovers, as built" below).
- **i2ctest** (test driver, `driver.test=i2c`) and **i2cdrivertest**:
  every grant kind on the SSDT's FPOS0001 device.
- **Test devices**: the GPIO simulator (`Drivers.GpioSimulator`,
  FPOS0002, `driver.test=gpio`: 8 lines, edge and level, pulled through
  `/dev/relays`) and the virtual sensor hub (`Relay.VirtualHidSensor`,
  `driver.test=hid-virtual`: the Framework 16's descriptor, its feature
  report kept, readings every interval while on).
- **drivers and Device Manager**: a relay's grant kinds, an I2C
  device's transfers, GPIO calls, ACPI evaluations and refusals,
  notifications; a HID collection's operations and drops; "Its grant
  reaches: I2C, GPIO, ACPI" in `devices show` and the JSON.

## Tests

- `make i2c-driver-replay-test` (host, 99 checks): SMBus emulation, the
  i801 transactions on a modelled ICH9 (byte, word, I2C block reads of
  1 and 32 bytes, a missing address, a stuck host killed, QEMU's early
  end), the I2C policy (addresses, flags, size, methods, `_DSM`), at24
  on modelled EEPROMs through each access, three busy tries, reads
  across the end, the manifests' I2C keys, hid-sensor-hub on the
  Framework 16's descriptor (on, readings, a reading in the error state
  dropped, off at stop).
- `make i2c-user-mode-driver-test` (QEMU, `driver.test=i2c,gpio,hid-virtual`,
  an SSDT compiled with iasl): see the script's header. at24 reads
  QEMU's `i2c-ddc` EDID at 58 through SMBus I2C block reads; reads
  stay alike while it crashes every 2 s; `devices restart`, `unbind`
  (the ledger finds nothing left) and `bind`; i2ctest's SMBus, GPIO,
  interrupts from the simulator, methods, `_DSM`, power, notifications;
  the virtual hub through hid-sensor-hub in user mode (also while
  crashing) and, on a second boot with
  `driver.mode=hid-sensor-hub:kernel`, in kernel mode.
- Also run: user-mode-driver-test, usb-user-mode-driver-test,
  device-classes-qemu-test, the core boot test, unsigned-loop-check,
  interrupt-handler-check, 0 warnings on amd64 and arm64.

## What to try on the laptops

- **Framework 16**: the sensor hub (`\_SB_.I2CA.ECSH`, FRMW0003) is
  now a `hid.sensor-hub` sub-node of the i2c-hid node, bound by
  hid-sensor-hub. `drivers` should list a relay for it with a HID
  collection line, `powerstat` an ambient light reading; with
  `driver.mode=hid-sensor-hub:kernel` the old `[light]` lines. See the
  first correction below: rematching now restarts the sub-node after
  the index, so it ends in user mode without a `devices restart`.
- **MSI GE76**: its i801 (the Alder Lake PCH's SMBus, 8086:51A3)
  should be driven (`[i2c] Intel SMBus host` in the log, `devices
  tree`). The memory's SPD EEPROMs (DDR5's spd5118 hubs, or DDR4's
  ee1004) are not at24 chips and have no driver yet, so nothing binds
  them. It has no HID sensor hub.

## Design corrections from U4

- **Rematching restarted only USB nodes** (fixed, below). A dual-mode
  driver bound at boot before the index (the sensor hub, bound when
  i2c-hid starts) stayed in kernel mode: `BoundInOtherMode` returned
  False for any node not on the USB bus.
- **A sensor hub is a sub-node, not part of i2c-hid.** The design had
  HID grants on a HID device; a sensor hub's collections are handed
  down by the transport as a function sub-node (`Io.HidFunctions`), so
  the transport (and the touchpad on the same bus) stays in the
  kernel, and the hub's driver can be either build.
- **The user-mode hub got no suspend and resume** (fixed, below). The
  kernel build turns the sensor off across sleep (`PowerEvent`); a
  relay-bound one stayed on (a few reports a second, dropped while
  suspended).
- **Sensor sampling is read only.** `DriverControlSensorSampling` is
  not sent to the driver; the sampling is what the driver published.
- **Read-only memory is a class of its own.** at24 publishes
  `DriverClassNvmem`; writes are refused in the relay, not in the
  driver, and the file is seekable (a new kind of character device).
- **One address a grant** (fixed, below). A chip of several addresses
  (24c04 and larger 8-bit-address EEPROMs, Linux's dummy clients) could
  not be driven through an I2C device grant.
- **QEMU's ICH9 ends an I2C block read a byte early** (at the
  BYTE_DONE written once LAST_BYTE is set, the last byte left in
  BLKDAT). The i801 driver takes that end for the last byte; on the
  hardware it never happens.

## The leftovers, as built

The three things U4 left (the corrections above) were built with the
driver design's last framework items.

- **Rematching on every bus** (`kernel/drivers/usb/Relay.Rematching.pas`):
  `BoundInOtherMode` takes any started node bound by a dual-mode
  driver in the other mode than the index settled on, whatever its bus
  (USB interfaces, function sub-nodes such as the sensor hub, I2C
  devices, PCI functions such as virtio-rng); only the root and
  composites are left alone. Each dual-mode driver's start binds a
  relay or drives the device itself as its mode says, so the restart
  is enough. `drivers mode NAME MODE` now outlasts `driver.mode=` for
  the rest of the boot (`TIndexedDriver.ModeSetWhileRunning` in
  `Relay.Index`): the forced mode is not applied again when the driver
  service registers the driver anew (it did, so the PCI test's switch
  went back at once).
- **The user-mode hub across suspend** (`kernel/relay/Relay.SystemPower.pas`):
  the power management's hooks (`Io.PowerManagement`, called by
  `Processes.SuspendToIdle` and `Processes.Suspend`) ask every running
  relay to send its host `Suspend` (message 7) before programs freeze
  and `Resume` (8) after they thaw, as Linux's `hid_sensor_suspend` and
  resume reach a sensor hub through its parent. A host has a second
  (`SuspendDeadline`) to answer; one that did not is restarted after
  the resume. While a host is suspended the relay sends no ping, checks
  no request deadline (`Relay.Worker.CheckDeadlines`) and fires no
  injected crash; at the resume the outstanding requests' deadlines
  move on by the time asleep (`PostponeRequestDeadlines`) and masked
  interrupts' ages start again, since the frozen host could not have
  answered them (the first run restarted hid-sensor-hub for "a request
  passed its deadline" after every sleep). libdriver hands the
  messages to `TDriver.Suspend` and `Resume`; hid-sensor-hub turns its
  sensors off and on as its kernel build's `PowerEvent` does. The log
  says `[relay] system suspend: N of M driver hosts suspended their
  devices`.
- **Chips of several addresses** (protocol 1.7, `shared/Abi.Drivers.inc`;
  built behind an interim `shared/PendingDriversAbi.inc` and moved in
  by its last commit; the description's `AddressCount`): an
  I2C grant claims the chip's other addresses with
  `ControlGrantI2cClaimAddresses` (`TAbiGrantI2cAddresses`: the count,
  up to 8, and the shift; address N is the grant's own plus N shl the
  shift), as at24's `at24_make_dummy_client` makes dummy clients with
  `i2c_new_dummy_device`. Each must be a 7-bit address (1 to 7Fh,
  `i2c_check_addr_validity`) that no other I2C device of the bus has
  and no other grant claimed (`i2c_check_addr_busy`):
  `ErrorInvalidArgument` or `ErrorBusy`, nothing claimed then. A ring
  entry names its address by index in its Code's bits 24-26
  (`DriverI2cAddressIndexMask`); `Relay.I2cPolicy` refuses an index
  past those claimed. `TAbiGrantI2cDescription.Reserved` carries the
  count (`AddressCount` once the ABI has it). In libdriver,
  `TI2cDeviceBus.ClaimAddresses` and `AddressIndex`; the model bus has
  `BankSize` bytes behind each address and a list of busy addresses.
  at24 claims `At24AddressCount` addresses with `At24BankShift` (2 for
  the 24c1025, `AT24_CHIP_DATA_BS`, 0 otherwise) and reads through
  `at24_translate_offset` (the bank is the offset shr 8, or shr 16 with
  16-bit addresses), the offset adjustment after it, as Linux. A read
  across two banks rolls over in the chip by plain I2C, as on Linux; by
  SMBus each command byte wraps in its bank, as Linux's regmap reads do
  too (Linux reads whole chunks at the first bank's client).

Tests: `make i2c-driver-replay-test` (126 checks; new: the policy's
address index, at24 on a 24c04 by SMBus I2C block reads (both banks,
the second at address 1), a plain I2C read across the banks, a 24c04
whose second address another device has (`ErrorBusy`), a 24c1025's
second address four up and an offset past 64 KiB, a 24c00's eight
addresses, addresses past 7Fh refused); `make i2c-user-mode-driver-test`
gained the suspend to idle (the hub told, its sensors off and on, no
restart) and a third boot with `tools/I2cUserModeTest/i2c-address-devices.asl`
(a 24c04 at 56 over QEMU's SMBus EEPROMs at 56 and 57, read in its
second bank; a 24c04 at 53 refused 54, which a 24c02 node has);
`make user-mode-pci-qemu-test` (intel) switches virtio-rng between the
modes with `drivers mode` and a driver service restart.

