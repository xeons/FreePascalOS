{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  User-mode drivers: the protocol between the kernel's device relay and
  a driver host (/bin/driverhost), the kernel's port for the driver
  service, device grants and interrupt objects, and /dev/relays.
  Included at the end of Abi.SystemCalls.inc.
  docs/architecture/driver-framework-user-mode.md has the whole story.

  Versions. The protocol has a major and a minor version
  (DriverProtocolMajor, DriverProtocolMinor). The relay speaks majors
  DriverProtocolOldestMajor to DriverProtocolMajor; a host states its
  range in its answer to the hello, and the highest common major is
  used. Within a major, records only grow at the end and every record
  starts with its size (TAbiDriverMessageHeader.Size for messages),
  unknown fields are zero, an unknown message kind or ring operation is
  answered ErrorUnsupported, and unknown flags are refused.

  Three kinds of traffic:

  - The control channel: a channel whose relay end the kernel holds.
    Every message starts with TAbiDriverMessageHeader. The relay's
    messages (DriverMessageHello and on) are answered by the host with a
    message of the same kind whose Answers is the Sequence answered and
    whose Status is the result; the host's own messages
    (DriverMessagePublishClassDevice and on) need no answer.
  - Request rings: one section per class device (DriverRingSectionBytes)
    with a header page, a submission ring the relay writes, a
    completion ring the host writes, and a transfer pool. Entries are
    TAbiDriverRingEntry, 64 bytes. Each index is written by one side
    only. A consumer that is about to wait sets its Sleeping word, looks
    at the ring once more, and only then waits; a producer signals the
    other side's event only when that word is set (and clears it).
  - Grant calls: CallControlHandleWithData on the device grant
    (ControlGrant*) and on interrupt objects (ControlInterrupt*).

  The driver service connects to the kernel's port DriverServicePortName
  (root only, one connection at a time) and receives
  DriverServiceStartHost messages, each with the control channel end of
  a new host as its one handle; it answers with
  DriverServiceHostStarted naming the host's process.
}

const
  DriverProtocolMajor = 1;
  { 1.1: bus grants for USB interfaces (TAbiDriverAddDevice.BusKind,
    ControlGrantUsb*, the bus ring), the keyboard light and gamepad
    classes and their class events, the driver service's driver index.
    1.2: streams (U2): a USB grant's stream pool
    (ControlGrantUsbOpenStream), isochronous transfers with per-packet
    status (DriverUsbIsochronousIn, DriverUsbIsochronousOut,
    TAbiUsbIsochronousPacket), alternate settings
    (DriverUsbSetInterface), bulk transfers in the stream pool
    (DriverEntryStreamPool), the interfaces a grant claims with its own
    (TAbiGrantUsbDescription.Claimed), the camera class
    (DriverClassCamera, DriverControlCamera*, class pools through
    ControlGrantMapClassPool).
    1.3: U3: the serial port class (DriverClassSerial, DriverControlSerial*,
    TAbiDriverSerialEvent), drivers of a user-mode class service
    (DriverClassService), vendor requests to a device whose interfaces
    are all vendor-specific (TAbiGrantUsbDescription.GrantFlags), bulk IN
    reads that wait for the device, and raw access for programs
    (/dev/usb: ControlUsbRaw*).
    1.4: I2C, GPIO, ACPI and HID grants (U4): I2C device grants
    (DriverBusI2cDevice, ControlGrantI2cDescribe, I2C and SMBus
    transfers through the bus ring, ControlGrantOpenBusRing), GPIO lines
    (ControlGrantGpio*), the device's own ACPI methods, power state and
    notifications (ControlGrantAcpi*, ControlGrantSetPower), HID
    collection grants (DriverBusHidCollection, ControlGrantHid*, report
    operations through the bus ring), the sensor class
    (DriverClassSensor, DriverControlSensor*), the read-only memory class
    (DriverClassNvmem), match texts and ACPI policy in the driver index
    (TAbiDriverServiceDriver's MatchTexts, AcpiMethods, AcpiFunctions),
    the grant kinds a relay's driver holds (TAbiRelayStatus.GrantKinds).
    1.5: PCI grants (U5). A PCI function's grant (DriverBusPciFunction):
    its description (ControlGrantPciDescribe), its configuration space
    read whole and written through the kernel's policy
    (ControlGrantPciReadConfig, ControlGrantPciWriteConfig), its memory
    BARs mapped (ControlGrantMapMemory) or read and written by call
    (ControlGrantReadMemory, ControlGrantWriteMemory), its I/O BARs by
    call (ControlGrantPortRead, ControlGrantPortWrite,
    ControlGrantPortScript), its interrupts (the message interrupt, MSI-X
    entry 0 or MSI, and the INTx line, as interrupt objects), decoding
    and bus mastering (ControlGrantEnableDevice, ControlGrantEnableDma),
    DMA buffers in the host's own IOMMU domain (ControlGrantAllocateDma,
    ControlGrantFreeDma), its reset (ControlGrantResetDevice); the
    random number, input and block classes (DriverClassRandom,
    DriverClassInput, DriverClassBlock); a PCI driver's grant policy in
    the driver index (DriverServiceRegisterPciPolicy); PCI matches.
    1.6: an input device's lights (U5): an input class device published
    with DriverInputLights is sent its keyboard's lock lights
    (DriverControlInputLights) when they change, when it is published
    and after a restart.
    1.7: I2C chips that take several addresses (U4): an I2C grant claims
    the chip's other addresses (ControlGrantI2cClaimAddresses, checked
    free on the bus as Linux's i2c_new_dummy_device checks them), its
    ring entries name the address by index in Code
    (DriverI2cAddressIndexMask), and its description says how many it
    reaches (TAbiGrantI2cDescription.AddressCount). }
  DriverProtocolMinor = 7;
  DriverProtocolOldestMajor = 1;

  DriverNameLength = 32;
  DriverVersionLength = 16;
  DriverIdentifierLength = 64;
  DriverTextLength = 128;

  { The kernel's port the driver service connects to. }
  DriverServicePortName = 'drivers';

  { --- The control channel ------------------------------------------- }

  { Relay to host; answered with the same kind. }
  DriverMessageHello = 1;
  DriverMessageAddDevice = 2;
  DriverMessageStartDevice = 3;
  DriverMessageStopDevice = 4;
  DriverMessageRemoveDevice = 5;
  DriverMessageSurpriseRemoved = 6;
  DriverMessageSuspend = 7;
  DriverMessageResume = 8;
  DriverMessagePowerDown = 9;
  DriverMessagePowerUp = 10;
  DriverMessageArmWake = 11;
  DriverMessageDisarmWake = 12;
  DriverMessageDiagnose = 13;
  DriverMessageDump = 14;
  DriverMessagePing = 15;
  DriverMessageOpenClient = 16;
  DriverMessageCloseClient = 17;
  DriverMessageSetupStream = 18;
  { Host to relay; not answered. }
  DriverMessagePublishClassDevice = 32;
  DriverMessageWithdrawClassDevice = 33;
  DriverMessageReportFailure = 34;
  DriverMessageSaveRestartRecord = 35;
  DriverMessageHoldPower = 36;
  DriverMessageReleasePower = 37;
  DriverMessageChildFound = 38;
  DriverMessageChildGone = 39;
  DriverMessageCounters = 40;

  { TAbiDriverStopDevice.Reason. }
  DriverStopUnload = 1;
  DriverStopSwap = 2;
  DriverStopPower = 3;
  DriverStopRecovery = 4;

  { TAbiDriverHello.CheckFlags: what the checker (driver.check=) turned
    on for this driver. }
  DriverCheckStrictProtocol = $01;
  DriverCheckTightDeadlines = $02;
  DriverCheckHeap = $04;

  { TAbiDriverReportFailure.Severity. }
  DriverFailureWarning = 1;
  DriverFailureDeviceBroken = 2;

  { Class devices a driver may publish (TAbiDriverStartAnswer.Classes). }
  DriverClassTest = 1;
  { A keyboard backlight (Io.KeyboardBacklight): the relay asks the
    level with DriverControlLightGet and sets it with
    DriverControlLightSet; the driver publishes the light with a class
    event (DriverClassEventLightPublished). }
  DriverClassKeyboardLight = 2;
  { A game controller (Io.Gamepads): the driver publishes it and its
    state with class events; rumble and lights come down as writes
    (DriverControlGamepadRumble, DriverControlGamepadLights). }
  DriverClassGamepad = 3;
  { A camera (Io.Cameras): the driver publishes what it is and its modes
    with camera events (DriverControlCameraEvent), the relay asks it to
    configure, start, stop and read or set controls, and keeps fill
    reads posted (DriverControlCameraFill), each naming a frame buffer of
    the camera's frame pool (ControlGrantMapClassPool) that the driver
    fills with one frame. }
  DriverClassCamera = 4;
  { A serial port (1.3): /dev/serialN with the serial port ABI
    (Abi.SerialPorts.inc), kept by the relay (Relay.SerialClass). The
    driver says what the port is and how its modem inputs change with
    serial events (DriverControlSerialEvent), hands received bytes up by
    completing the receive reads the relay keeps posted
    (DriverControlSerialReceive), and takes what programs write as
    transmit writes (DriverControlSerialTransmit) and the line's
    settings, modem outputs, break and purges as control requests. }
  DriverClassSerial = 5;
  { A driver of a class whose framework is a user-mode service (1.3):
    printers, scanners, fingerprint readers, smart card readers. The
    relay publishes nothing; the driver service connects the host to the
    service's port its manifest names ([service] port) and the driver
    speaks that service's protocol over it. }
  DriverClassService = 6;
  { 1.4. A sensor (Io.Sensors, an IIO device; an ambient light sensor
    also feeds Io.AmbientLight): the driver publishes it and its
    readings with sensor events (DriverControlSensorEvent); the relay
    keeps the sensor across the driver's restarts. }
  DriverClassSensor = 7;
  { 1.4. A read-only memory (an EEPROM's contents, Linux's nvmem): a
    device file /dev/nvmemN whose reads (at their offset) the driver
    answers; the relay refuses writes and controls but
    DriverControlNvmemSize. }
  DriverClassNvmem = 8;
  DriverMaximumClassDevices = 4;

  { TAbiDriverAddDevice.BusKind: what the grant reaches. }
  { Resources: registers, interrupt lines (ControlGrantDescribe). }
  DriverBusResources = 0;
  { One USB interface of a device the kernel's host controller driver
    drives (ControlGrantUsb*, the bus ring). }
  DriverBusUsbInterface = 1;
  { 1.4. One device on an I2C bus (or SMBus) the kernel's controller
    driver drives: transfers to its own address only, through the bus
    ring (ControlGrantOpenBusRing); its GPIO lines and ACPI methods
    (ControlGrantGpio*, ControlGrantAcpi*). }
  DriverBusI2cDevice = 2;
  { 1.4. The top-level collections of a HID device whose transport
    (I2C-HID, USB) stays the kernel's: the report descriptor
    (ControlGrantHidReadDescriptor), input reports of the granted report
    ids, get and set of their feature and output reports, through the
    bus ring. }
  DriverBusHidCollection = 3;

  { TAbiRelayStatus.GrantKinds and TAbiDeviceBinding.GrantKinds: what a
    relay's driver may reach. }
  DriverGrantRegisters = $0001;
  DriverGrantInterrupts = $0002;
  DriverGrantUsb = $0004;
  DriverGrantI2c = $0008;
  DriverGrantGpio = $0010;
  DriverGrantAcpi = $0020;
  DriverGrantHid = $0040;

  { The most a restart record holds (one message). }
  DriverRestartRecordBytes = 8192;

  { --- Request rings ------------------------------------------------- }

  DriverRingEntryBytes = 64;
  DriverRingEntries = 64;
  DriverRingMagic = $474E4952; { 'RING' }
  { The section: the header page, the submission ring's page, the
    completion ring's page, then the transfer pool. }
  DriverRingSubmissionOffset = 4096;
  DriverRingCompletionOffset = 8192;
  DriverRingPoolOffset = 12288;
  DriverRingPoolBytes = 65536;
  DriverRingSectionBytes = DriverRingPoolOffset + DriverRingPoolBytes;
  { The most entries a reader takes in one pass before it lets others
    run (and looks at its other work). }
  DriverRingBatch = 32;

  { TAbiDriverRingEntry.Operation, submissions. }
  DriverRequestRead = 1;
  DriverRequestWrite = 2;
  DriverRequestControl = 3;
  { RequestId names an earlier request to give up; the driver completes
    that one (cancelled, or normally if it had just finished) and never
    completes the cancel entry itself. }
  DriverRequestCancel = 4;
  { Completions carry the operation they complete. }

  { TAbiDriverRingEntry.Flags. }
  { A request sent again to a new instance after a restart. }
  DriverEntryReplayed = $0001;
  { Bus ring, bulk transfers (1.2): BufferOffset and BufferLength are in
    the grant's stream pool (ControlGrantUsbOpenStream), up to
    DriverUsbStreamTransferMaximum bytes, not in the ring's pool. }
  DriverEntryStreamPool = $0002;
  DriverEntryKnownFlags = $0003;

  { Class requests the relay sends (TAbiDriverRingEntry.Code of a
    DriverRequestControl, DriverRequestRead or DriverRequestWrite). }
  { A read of a class event (TAbiDriverClassEvent in the pool): the relay
    keeps a few posted, without a deadline; the driver completes one
    when it has something to publish. }
  DriverControlClassEvent = 1200;
  { Keyboard light: the level now (the completion's Value, percent). }
  DriverControlLightGet = 1201;
  { Keyboard light: set the level (Value, percent). }
  DriverControlLightSet = 1202;
  { Gamepad: a write of a TAbiGamepadRumble. }
  DriverControlGamepadRumble = 1203;
  { Gamepad: a write of a TAbiGamepadLights. }
  DriverControlGamepadLights = 1204;
  { Camera (1.2): a read of a TAbiDriverCameraEvent (what the camera is,
    its modes), kept posted like DriverControlClassEvent, no deadline. }
  DriverControlCameraEvent = 1210;
  { Camera: negotiate mode Value (low 32 bits) at the interval in the
    high 32 bits (100 ns units, 0: the mode's default); the completion's
    Value: the interval agreed (low 32 bits) and the largest frame in
    bytes (high 32 bits). }
  DriverControlCameraConfigure = 1211;
  { Camera: stream what was configured into the frame pool whose serial
    is Value (ControlGrantMapClassPool). }
  DriverControlCameraStart = 1212;
  DriverControlCameraStop = 1213;
  { Camera: a read of a TAbiCameraControl, the control's number in
    Value. }
  DriverControlCameraGetControl = 1214;
  { Camera: a write of a TAbiCameraControl (its Control and Value). }
  DriverControlCameraSetControl = 1215;
  { Camera: a read of a TAbiDriverCameraFrame, kept posted while
    streaming, no deadline: fill frame buffer Value (low 32 bits) of the
    frame pool whose serial is in the high 32 bits with the next frame,
    and complete it when the frame ends. }
  DriverControlCameraFill = 1216;
  { Serial port (1.3): a read of a TAbiDriverSerialEvent, kept posted,
    no deadline. }
  DriverControlSerialEvent = 1220;
  { Serial port: a read of received bytes (up to the request's length),
    kept posted, no deadline: completed when bytes came. }
  DriverControlSerialReceive = 1221;
  { Serial port: a write of bytes to send; the completion's Value is how
    many the device took (all of them unless it failed). }
  DriverControlSerialTransmit = 1222;
  { Serial port: the line settings (Value: packed as
    ControlSerialSetSettings's argument); ErrorUnsupported for what the
    chip cannot do. }
  DriverControlSerialSettings = 1223;
  { Serial port: the modem outputs (Value: SerialModemDtr and
    SerialModemRts set or not). }
  DriverControlSerialModemLines = 1224;
  { Serial port: Value 1 holds a break, 0 ends it. }
  DriverControlSerialBreak = 1225;
  { Serial port: Value SerialPurge* bits: the chip's own buffers emptied. }
  DriverControlSerialPurge = 1226;
  { Serial port: Value 1, a program took the port for data (the chip
    enabled, its settings applied next); 0, it let it go (the chip
    quieted). }
  DriverControlSerialOpen = 1227;

  { TAbiDriverSerialEvent.Kind. }
  { What the port is (Name, SerialKind, Capabilities, MaximumBaud). }
  DriverSerialEventPublished = 1;
  { The modem inputs changed (ModemInputs), or errors came (Errors), or
    the chip's transmitter emptied (TransmitterEmpty). }
  DriverSerialEventStatus = 2;

  { TAbiDriverCameraEvent.Kind. }
  { The camera, and its first modes. }
  DriverCameraEventPublished = 1;
  { More of its modes (FirstMode on). }
  DriverCameraEventModes = 2;
  DriverCameraEventModesEach = 32;

  { TAbiDriverClassEvent.Kind. }
  DriverClassEventLightPublished = 1;
  { The light may have lost its level (the device was reset). }
  DriverClassEventLightLostLevel = 2;
  DriverClassEventGamepadConnected = 3;
  DriverClassEventGamepadState = 4;
  DriverClassEventGamepadDisconnected = 5;

  { Sensor (1.4): a read of a TAbiDriverSensorEvent, kept posted like
    DriverControlClassEvent, no deadline. }
  DriverControlSensorEvent = 1230;
  { Sensor: readings every Value milli-hertz from now on (a client set
    sampling_frequency). }
  DriverControlSensorSampling = 1231;
  { Read-only memory: its size in bytes (the completion's Value). }
  DriverControlNvmemSize = 1232;
  { TAbiDriverSensorEvent.Kind. }
  { The sensor: its IIO name, channels, sampling. }
  DriverSensorEventPublished = 1;
  { Readings (Values, one a channel, Mask the channels read). }
  DriverSensorEventReading = 2;
  DriverSensorMaximumChannels = 4;
  DriverSensorNameLength = 24;

  { --- The bus ring of a USB interface grant ------------------------ }

  { ControlGrantUsbOpenRing gives the host a ring section laid out as a
    class device's (DriverRingSectionBytes), used the other way round:
    the host submits transfers, the kernel completes them. The host
    places each transfer's data in the pool itself (BufferOffset,
    BufferLength); the kernel checks every range. Operations
    (TAbiDriverRingEntry.Operation): }
  { Code: the setup packet, bmRequestType in bits 0-7, bRequest 8-15,
    wValue 16-31, wIndex 32-47, wLength 48-63; BufferLength must be
    wLength. }
  DriverUsbControl = 16;
  { Code: the endpoint address. One report of the interrupt IN endpoint
    (the kernel reads it over and over from the first such read on);
    the completion's Offset is when the report arrived in the kernel,
    in microseconds since boot. Reports that come while no read waits
    are kept, a few, the oldest dropped first. }
  DriverUsbInterruptIn = 17;
  DriverUsbInterruptOut = 18;
  DriverUsbBulkIn = 19;
  DriverUsbBulkOut = 20;
  { Code: the endpoint address; CLEAR_FEATURE(ENDPOINT_HALT). }
  DriverUsbClearHalt = 21;
  { 1.2. Code: the endpoint address. Value: how many packets (1 to
    DriverUsbIsochronousMaximumPackets); BufferOffset and BufferLength:
    their TAbiUsbIsochronousPacket records in the ring's pool, each
    naming its bytes in the stream pool (an IN packet within one page).
    The packets go to the endpoint of the setting selected last, one a
    service interval, in order, after those submitted before; the
    completion comes when every packet has finished, with each record's
    Actual, Status and Frame filled in, Value the bytes moved, Offset
    when the last finished (microseconds since boot). Status:
    ErrorNone, or ErrorInterrupted (cancelled), ErrorTimedOut (its
    deadline), ErrorNoDevice. }
  DriverUsbIsochronousIn = 22;
  DriverUsbIsochronousOut = 23;
  { Code: the interface number (bits 0-7) and the alternate setting
    (bits 8-15): SET_INTERFACE for one of the grant's interfaces, with
    the endpoints of its old setting closed and those of its new one
    opened (bandwidth: ErrorNoSpace when the host controller has not
    enough). }
  DriverUsbSetInterface = 24;
  DriverUsbIsochronousMaximumPackets = 64;
  { A bulk transfer in the stream pool moves at most this. }
  DriverUsbStreamTransferMaximum = 65536;
  { The largest stream pool. }
  DriverUsbStreamPoolMaximum = 8 * 1024 * 1024;
  { TAbiUsbIsochronousPacket.Status beyond the Abi errors: the packet
    was missed (the controller passed its service interval by). }
  DriverUsbPacketMissed = -1;
  { (DriverRequestCancel names a transfer to give up: an interrupt IN
    read still waiting completes ErrorInterrupted; one being carried
    out completes as it ends.) }
  { The deadline in a submission (uptime milliseconds, 0 none): a read
    still waiting then completes ErrorTimedOut. }

  { TAbiGrantUsbEndpoint.Attributes bits 0-1, as in the descriptor. }
  GrantUsbEndpointControl = 0;
  GrantUsbEndpointIsochronous = 1;
  GrantUsbEndpointBulk = 2;
  GrantUsbEndpointInterrupt = 3;
  GrantUsbMaximumEndpoints = 16;
  { TAbiGrantUsbDescription.GrantFlags (1.3). }
  { Vendor requests to the device (bmRequestType 40h/C0h) are allowed:
    every interface of its configuration is the grant's or
    vendor-specific (class FFh), as on serial adapters, whose chips take
    their commands at the device (FTDI, CH34x, PL2303). }
  GrantUsbVendorDeviceRequests = $0001;
  { The grant is a program's (raw access, ControlUsbRawOpen), not a
    driver host's. }
  GrantUsbRawAccess = $0002;
  { (DriverUsbBulkIn, 1.3: a read in the ring's pool waits for the
    device as an interrupt IN read does: the kernel reads the endpoint
    over and over from the first such read on, and what comes while no
    read waits is kept, the endpoint paused once a few transfers' worth
    wait, so nothing is dropped.) }

  { --- Device grants (CallControlHandleWithData on a grant) ---------- }

  { TAbiGrantDescription out. }
  ControlGrantDescribe = 1100;
  { TAbiGrantInterrupt in (the resource's index); returns the handle
    of a new interrupt object. }
  ControlGrantConnectInterrupt = 1101;
  { TAbiGrantMemoryAccess: a register read or write through the call
    (resources too small to map, or that share a page). }
  ControlGrantReadMemory = 1102;
  ControlGrantWriteMemory = 1103;
  { A USB interface grant: TAbiGrantUsbDescription out. }
  ControlGrantUsbDescribe = 1104;
  { A USB interface grant: TAbiGrantUsbRing out, with three new handles
    in the caller's table (the ring section, the event the host signals
    when it submitted, the event the kernel signals when it completed).
    Once per grant. }
  ControlGrantUsbOpenRing = 1105;
  { A USB interface grant (1.2): TAbiGrantUsbStream; the stream pool, a
    section of Bytes (a multiple of 4096, at most
    DriverUsbStreamPoolMaximum) whose pages the host controller moves
    isochronous packets and stream-pool bulk transfers to and from.
    Once per grant. }
  ControlGrantUsbOpenStream = 1106;
  { 1.2: TAbiGrantClassPool; a class device's buffer pool (a camera's
    frame buffers) as a section handle, the one whose serial the
    relay's request named. }
  ControlGrantMapClassPool = 1107;
  { A USB interface grant (1.2): TAbiGrantUsbConfigurationPiece, then up
    to GrantUsbConfigurationPieceBytes bytes of the device's whole
    configuration descriptor (wTotalLength, up to 64 KiB) from Offset;
    the host reads piece after piece (a control call's record is at
    most MaximumControlDataBytes). }
  ControlGrantUsbReadConfiguration = 1108;
  GrantUsbConfigurationPieceBytes = 8192;

  { --- I2C, GPIO, ACPI and HID grants (1.4) -------------------------- }

  { TAbiGrantUsbRing out (the same record for every bus): the bus ring
    of an I2C or HID grant, laid out as a USB grant's. Once per grant
    instance. }
  ControlGrantOpenBusRing = 1180;
  { An I2C grant: TAbiGrantI2cDescription out. }
  ControlGrantI2cDescribe = 1181;
  { TAbiGrantGpioDescription out: the GPIO lines the node's resources
    list (GpioIo and GpioInt, in their order). }
  ControlGrantGpioDescribe = 1182;
  { TAbiGrantGpioAccess: a GpioIo line's level (Value out), set (Value
    in; an output line), or its direction (Output 0 or 1, Value the
    level an output starts at), within what the resource restricts. }
  ControlGrantGpioRead = 1183;
  ControlGrantGpioWrite = 1184;
  ControlGrantGpioDirection = 1185;
  { TAbiGrantAcpiEvaluate, the argument's bytes after it in, the
    result's bytes after it out: a method of the device's own scope that
    the driver's manifest lists, or its _DSM with a listed UUID and
    function (function 0, which says what there is, always). }
  ControlGrantAcpiEvaluate = 1186;
  { The device's ACPI notifications (Notify) as an interrupt object
    (edge, its count the notifications); the handle is returned. }
  ControlGrantAcpiConnectNotify = 1187;
  { TAbiGrantAcpiNotifications out: the values notified since the last
    take. }
  ControlGrantAcpiTakeNotifications = 1188;
  { TAbiGrantPower in: D0 or D3 (the kernel runs the device's _PS0 or
    _PS3 and its power resources). }
  ControlGrantSetPower = 1189;
  { A HID grant: TAbiGrantHidDescription out. }
  ControlGrantHidDescribe = 1194;
  { A HID grant: TAbiGrantUsbConfigurationPiece then the report
    descriptor's bytes from Offset, as ControlGrantUsbReadConfiguration. }
  ControlGrantHidReadDescriptor = 1195;
  { An I2C grant (1.7), TAbiGrantI2cAddresses in and out: the chip's
    other addresses (Linux's dummy clients of at24 and of other chips
    that answer at several addresses), claimed for the grant until it
    ends. Each must be a 7-bit address (1 to 7Fh, as
    i2c_check_addr_validity) that no other device on the bus has
    (i2c_check_addr_busy): ErrorInvalidArgument (a count of 0 or over
    DriverI2cMaximumAddresses, a shift over 3, an address out of range,
    a ten-bit grant), ErrorBusy (one is taken: nothing is claimed).
    Asked again it replaces the claim. }
  ControlGrantI2cClaimAddresses = 1196;
  DriverI2cMaximumAddresses = 8;

  { The bus ring of an I2C grant: operations. Every transfer goes to
    the grant's own address, or (1.7) to one it claimed, by index. }
  { Value: how many bytes of the buffer are written first; the rest of
    BufferLength is read after a repeated start (a register's address,
    then its contents). Either part may be empty, not both. What is
    read comes back at the buffer's start; the completion's Value: the
    bytes read. Code: 0 (anything else is refused). Status: ErrorNone,
    ErrorNoSuchAddress (nobody answered), ErrorIo (a byte refused),
    ErrorWouldBlock (arbitration lost), ErrorTimedOut,
    ErrorUnsupported (the controller cannot: an SMBus host has no plain
    I2C), ErrorNoDevice. }
  DriverI2cTransfer = 48;
  { An SMBus transaction. Code: the protocol (bits 0-7, DriverSmbus*),
    DriverSmbusRead (bit 8) for a read, the command byte (bits 16-23).
    The buffer: a byte, a word (little endian), or a block (its count
    first, then up to DriverSmbusBlockMaximum bytes); a read's comes
    back the same way, its Value the bytes. Controllers that only do I2C
    have it carried out as I2C transfers (as Linux's
    i2c_smbus_xfer_emulated). }
  DriverI2cSmbus = 49;
  { DriverI2cTransfer's and DriverI2cSmbus's Code (1.7): the index of
    the address (0, the grant's own; 1 to AddressCount - 1, the claimed
    ones) in bits 24-26. }
  DriverI2cAddressIndexShift = 24;
  DriverI2cAddressIndexMask = $07000000;
  DriverSmbusQuick = 0;
  DriverSmbusByte = 1;
  DriverSmbusByteData = 2;
  DriverSmbusWordData = 3;
  DriverSmbusProcessCall = 4;
  DriverSmbusBlockData = 5;
  DriverSmbusI2cBlockData = 6;
  DriverSmbusBlockProcessCall = 7;
  DriverSmbusRead = $100;
  DriverSmbusBlockMaximum = 32;
  { The most one I2C transfer moves through the ring (a pool slot). }
  DriverI2cTransferMaximum = 4096;

  { TAbiGrantI2cDescription.Functionality (Linux's I2C_FUNC_*). }
  DriverI2cFunctionI2c = $0001;
  DriverI2cFunctionTenBit = $0002;
  DriverI2cFunctionSmbusQuick = $0004;
  DriverI2cFunctionSmbusByte = $0008;
  DriverI2cFunctionSmbusByteData = $0010;
  DriverI2cFunctionSmbusWordData = $0020;
  DriverI2cFunctionSmbusProcessCall = $0040;
  DriverI2cFunctionSmbusBlockData = $0080;
  DriverI2cFunctionSmbusReadI2cBlock = $0100;
  DriverI2cFunctionSmbusWriteI2cBlock = $0200;
  DriverI2cFunctionSmbusBlockProcessCall = $0400;
  DriverI2cFunctionSmbusPec = $0800;
  { TAbiGrantI2cDescription.Flags. }
  DriverI2cTenBitAddress = $0001;

  { The bus ring of a HID grant: operations. Code bits 8-15: the report
    id (0 for a device without ids). }
  { A read: the next input report of the granted ids, in the order they
    came (Code: DriverHidAnyReport), its id first when the device
    numbers its reports; Offset: when it came (microseconds since
    boot). Reports that come while no read waits are kept, a few. }
  DriverHidInputReport = 56;
  { GET_REPORT: Code bits 0-7 the type (DriverHidReport*), 8-15 the id;
    the report (its id first when numbered) comes back in the buffer,
    Value its length. }
  DriverHidGetReport = 57;
  { SET_REPORT: the buffer holds the report (its id first when
    numbered). }
  DriverHidSetReport = 58;
  DriverHidReportInput = 1;
  DriverHidReportOutput = 2;
  DriverHidReportFeature = 3;
  DriverHidAnyReport = $FF;
  DriverHidMaximumReport = 4096;

  { TAbiGrantGpioLine.Kind. }
  GrantGpioIo = 1;
  GrantGpioInterrupt = 2;
  { TAbiGrantGpioLine.Flags. }
  GrantGpioActiveLow = $0001;
  GrantGpioLevelTriggered = $0002;
  GrantGpioPullUp = $0004;
  GrantGpioPullDown = $0008;
  { GpioIo's restriction: the line may only be an input, or an output. }
  GrantGpioInputOnly = $0010;
  GrantGpioOutputOnly = $0020;
  GrantGpioWakeCapable = $0040;
  GrantGpioShared = $0080;
  GrantMaximumGpioLines = 8;

  { TAbiGrantAcpiEvaluate.ArgumentKind and ResultKind. }
  GrantAcpiNone = 0;
  GrantAcpiInteger = 1;
  GrantAcpiBuffer = 2;
  GrantAcpiString = 3;
  { A result only: a package of integers (each 8 bytes, little endian). }
  GrantAcpiIntegers = 4;
  GrantAcpiArgumentMaximum = 256;
  GrantAcpiResultMaximum = 1024;
  GrantAcpiMaximumNotifications = 16;
  { TAbiGrantPower.State. }
  GrantPowerD0 = 0;
  GrantPowerD3 = 3;

  { TAbiGrantResource.Kind. }
  GrantResourceMemory = 1;
  GrantResourcePorts = 2;
  GrantResourceInterrupt = 3;
  { TAbiGrantResource.Flags. }
  GrantResourceLevelTriggered = $01;
  GrantResourceMappable = $02;
  GrantMaximumResources = 8;

  { Interrupt objects (CallControlHandleWithData, TAbiInterruptState). }
  { Out: the interrupts counted since the last take (Count), cleared;
    the object stops being signalled. }
  ControlInterruptTake = 1120;
  { A level-triggered source: the driver quieted the device; the kernel
    unmasks it (and it fires again if the device still asserts). }
  ControlInterruptAcknowledge = 1121;

  { --- The driver service's port ------------------------------------- }

  { Kernel to service: start a host for a relay; one handle, the host's
    control channel end. }
  DriverServiceStartHost = 1;
  { Service to kernel: the host's process (or why there is none). }
  DriverServiceHostStarted = 2;
  { Service to kernel, first: who it is (the service's protocol). }
  DriverServiceHello = 3;
  { Service to kernel: one user-mode driver of the driver index
    (TAbiDriverServiceDriver), from its package's manifest. }
  DriverServiceRegisterDriver = 4;
  { Service to kernel: every driver of the index was sent. Nodes that
    wait for a user-mode driver not in it stop waiting. }
  DriverServiceIndexDone = 5;

  { TAbiDriverServiceDriver.Flags. }
  { mode lists "kernel" too: the kernel's driver of the same name is its
    kernel-mode build. }
  DriverIndexDualMode = $0001;
  { The mode chosen is user mode (else kernel mode, for a dual-mode
    driver). }
  DriverIndexUserMode = $0002;
  { A test driver: used only with driver.test=usb. }
  DriverIndexTest = $0004;
  DriverIndexKnownFlags = $0007;

  { TAbiDriverMatchText.Kind (1.4): an identifier of the node a match
    names besides its fields. }
  DriverMatchTextNone = 0;
  { An ACPI _HID or _CID ("PNP0C50"). }
  DriverMatchTextAcpiId = 1;
  { A device tree or PRP0001 compatible string ("atmel,24c02"). }
  DriverMatchTextCompatible = 2;
  { An I2C client name (i2c_device_id, "24c02"). }
  DriverMatchTextI2cName = 3;
  DriverMatchTextLength = 48;
  { ACPI policy from a manifest's [grant]. }
  DriverIndexMaximumAcpiMethods = 8;
  DriverIndexMaximumAcpiFunctions = 4;
  DriverIndexMaximumMatches = 16;
  DriverPropertyLength = 32;
  { A field of TAbiDriverMatch left out. }
  DriverMatchAny = $FFFFFFFF;

  { --- /dev/relays (root only) --------------------------------------- }

  { TAbiRelayList out: every relay. }
  ControlRelayList = 1140;
  { TAbiRelayCommand in. }
  ControlRelayTrace = 1141;
  { TAbiRelayTraceRead: the trace ring's entries from Next on. }
  ControlRelayReadTrace = 1142;
  { End the host now (drivers restart): it is restarted like after a
    crash, but the restart does not count against the limit. }
  ControlRelayRestart = 1143;
  { TAbiRelayCommand with Rules: fault injection (drivers inject). }
  ControlRelayInject = 1144;
  { A device marked failed is tried again. }
  ControlRelayEnable = 1145;
  { TAbiRelayCommand with Rules "NAME:user" or "NAME:kernel": the mode
    of a dual-mode driver from now on (devices bound from then on). }
  ControlRelaySetMode = 1146;
  { TAbiEventLatencyList out: interrupt to event latency, every path. }
  ControlRelayLatency = 1147;
  { Forgets the latency samples. }
  ControlRelayLatencyClear = 1148;
  { TAbiDriverIndexList out: the user-mode drivers the kernel knows. }
  ControlRelayListDrivers = 1149;
  { 1.4. TAbiRelayGpioSimulator: the GPIO simulator's (driver.test=gpio,
    Linux's gpio-sim) line Pin pulled to Value (-1: left alone), and
    its level and direction now. }
  ControlRelayGpioSimulator = 1150;

  RelayMaximumListed = 16;
  RelayTraceReadEntries = 64;
  RelayRulesLength = 64;

  { TAbiRelayStatus.State. }
  RelayStateWaitingForService = 1;
  RelayStateStarting = 2;
  RelayStateRunning = 3;
  RelayStateRecovering = 4;
  RelayStateFailed = 5;
  { Its device went away. }
  RelayStateRemoved = 6;
  { Waiting for the driver service to register its driver. }
  RelayStateWaitingForDriver = 7;

  { TAbiRelayStatus.BusKind is DriverBus*. }

  EventLatencyMaximumPaths = 16;
  EventLatencyNameLength = 32;
  { TAbiEventLatency.Mode. }
  EventLatencyKernelMode = 1;
  EventLatencyUserMode = 2;
  DriverIndexMaximumListed = 16;

  { TAbiRelayTraceEntry.Kind. }
  RelayTraceControlSent = 1;
  RelayTraceControlAnswered = 2;
  RelayTraceRequestSubmitted = 3;
  RelayTraceRequestCompleted = 4;
  RelayTraceInterruptDelivered = 5;
  RelayTraceInterruptAcknowledged = 6;
  RelayTraceGrantCall = 7;
  RelayTraceFailure = 8;
  RelayTraceRestart = 9;
  RelayTraceViolation = 10;

  { --- /dev/usb: raw access for programs (1.3) ---------------------- }
  { A program that talks to a USB device itself (libusb and what is built
    on it: flashing tools, scanner and SDR programs) opens /dev/usb:
    - ControlUsbRawList: TAbiUsbRawList out, every USB device with its
      interfaces and what drives each;
    - ControlUsbRawOpen: TAbiUsbRawOpen in; the call's result is the
      handle of a new USB interface grant (as a driver host's: the
      ControlGrantUsb* calls and the bus ring work on it, with
      GrantUsbRawAccess set) for an interface no driver has, bound to the
      calling process and released when it closes the handle or ends.
      Root may open any such interface; any other program only one the
      driver service authorized for its process (ControlUsbRawAuthorize)
      and never one of a class the system drives itself (hubs, storage,
      HID keyboards and pointers, audio, video, networking, wireless):
      ErrorAccessDenied;
    - ControlUsbRawAuthorize (the driver service, root): TAbiUsbRawOpen
      with ProcessId: that process may open that interface (until it
      ends, or the device goes);
    - ControlUsbRawReadDescriptors (anyone, as Linux's sysfs shows
      them): TAbiUsbRawDescriptorPiece in and out, then up to
      GrantUsbConfigurationPieceBytes of the device's configuration
      descriptor from Offset (the device descriptor in the record), so
      that a program lists devices with their descriptors before it
      opens one. }
  ControlUsbRawList = 1190;
  ControlUsbRawOpen = 1191;
  ControlUsbRawAuthorize = 1192;
  ControlUsbRawReadDescriptors = 1193;
  UsbRawMaximumDevices = 24;
  UsbRawMaximumInterfaces = 8;
  { TAbiUsbRawInterface.Bound. }
  UsbRawUnbound = 0;
  UsbRawKernelDriver = 1;
  UsbRawUserModeDriver = 2;
  { A program has it open (raw access). }
  UsbRawProgram = 3;

  { --- The test device (/dev/relaytest) ------------------------------ }

  { Handled by the relay itself: the class device's generation (bumped
    at every restart of its driver). }
  ControlRelayClassGeneration = 1160;
  { TAbiRelayClassStatistics out. }
  ControlRelayClassStatistics = 1161;
  { The test device's hardware: puts Argument in its data register and
    asserts its (level-triggered, software) interrupt line. }
  ControlRelayTestRaise = 1162;
  { Sent to the driver: answers Argument + 1 at once. }
  ControlRelayTestEcho = 1170;
  { Sent to the driver: completes after Argument milliseconds, or fails
    with ErrorTimedOut when its deadline comes first. }
  ControlRelayTestDelay = 1171;
  { Sent to the driver: never completes (until cancelled). }
  ControlRelayTestHold = 1172;
  { Sent to the driver: it crashes on purpose. }
  ControlRelayTestCrash = 1173;
  { Sent to the driver: it tries what its grant and its sandbox should
    refuse and answers a RelayProbe* bit for each refused. }
  ControlRelayTestProbe = 1174;
  { Sent to the driver: completes after Argument milliseconds, past its
    deadline (a driver that does not watch deadlines). }
  ControlRelayTestStall = 1175;
  { Sent to the driver: how many interrupts it handled, a count kept
    across its restarts in its restart record. }
  ControlRelayTestRecord = 1176;

  RelayProbeInterruptIndex = $0001;
  RelayProbeMemoryRange = $0002;
  RelayProbeGrantPassing = $0004;
  RelayProbeFileOpen = $0008;
  RelayProbePortConnection = $0010;
  RelayProbeNetwork = $0020;
  RelayProbeProcessCreation = $0040;
  RelayProbeNotRoot = $0080;
  RelayProbeLibraryLoad = $0100;
  RelayProbeAll = $01FF;

  { The test device's registers (resource 0, 16 bytes): }
  RelayTestRegisterStatus = 0;   { bit 0: the line is asserted; writing 1 clears it }
  RelayTestRegisterData = 4;     { the value raised }
  RelayTestRegisterCount = 8;    { interrupts raised so far }
  RelayTestRegisterBytes = 16;

type
  TAbiDriverMessageHeader = record
    { Bytes of the whole message. }
    Size: LongWord;
    { DriverMessage*. }
    Kind: LongWord;
    Sequence: LongWord;
    { The Sequence this answers; 0 for a message that is no answer. }
    Answers: LongWord;
    { In answers: ErrorNone or an Abi error code. }
    Status: LongInt;
    Reserved: LongWord;
  end;
  PAbiDriverMessageHeader = ^TAbiDriverMessageHeader;

  TAbiDriverHello = record
    Header: TAbiDriverMessageHeader;
    ProtocolMajor: LongWord;
    ProtocolMinor: LongWord;
    OldestMajor: LongWord;
    { DriverCheck*. }
    CheckFlags: LongWord;
    KernelBuild: array[0..31] of Char;
  end;

  TAbiDriverHelloAnswer = record
    Header: TAbiDriverMessageHeader;
    LowestMajor: LongWord;
    HighestMajor: LongWord;
    Minor: LongWord;
    Reserved: LongWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    DriverVersion: array[0..DriverVersionLength - 1] of Char;
  end;

  { Handles: the device grant. RestartRecordBytes of the last
    instance's record follow the record. }
  TAbiDriverAddDevice = record
    Header: TAbiDriverMessageHeader;
    RelayId: LongWord;
    { How many times the device's driver was restarted. }
    Generation: LongWord;
    RestartRecordBytes: LongWord;
    { DriverBus* (1.1; 0 before). }
    BusKind: LongWord;
    Identifier: array[0..DriverIdentifierLength - 1] of Char;
  end;

  TAbiDriverStartAnswer = record
    Header: TAbiDriverMessageHeader;
    ClassDeviceCount: LongWord;
    Classes: array[0..DriverMaximumClassDevices - 1] of LongWord;
    Reserved: LongWord;
  end;

  { Handles: the ring section, the event the relay signals (submissions
    waiting), the event the host signals (completions waiting). }
  TAbiDriverSetupStream = record
    Header: TAbiDriverMessageHeader;
    ClassDevice: LongWord;
    Queue: LongWord;
    SectionBytes: LongWord;
    EntryCount: LongWord;
  end;

  TAbiDriverStopDevice = record
    Header: TAbiDriverMessageHeader;
    { DriverStop*. }
    Reason: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverOpenClient = record
    Header: TAbiDriverMessageHeader;
    ClassDevice: LongWord;
    { Carried in each of the open's requests (TAbiDriverRingEntry.Context). }
    Context: LongWord;
    ProcessId: QWord;
    UserId: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverReportFailure = record
    Header: TAbiDriverMessageHeader;
    { DriverFailure*. }
    Severity: LongWord;
    Reserved: LongWord;
    Reporter: array[0..DriverNameLength - 1] of Char;
    Text: array[0..DriverTextLength - 1] of Char;
  end;

  { Bytes of the record follow (at most DriverRestartRecordBytes). }
  TAbiDriverSaveRestartRecord = record
    Header: TAbiDriverMessageHeader;
    Bytes: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverCounters = record
    Header: TAbiDriverMessageHeader;
    Values: array[0..7] of QWord;
  end;

  { One side's index of a ring, on a cache line of its own. }
  TAbiDriverRingIndex = record
    Index: LongWord;
    { Set by the consumer before it waits (on the consumer's line). }
    Sleeping: LongWord;
    Reserved: array[0..13] of LongWord;
  end;

  { The section's first page. The relay writes the fields after the
    indices once, before the host gets the section, and never reads them
    back. }
  TAbiDriverRingHeader = record
    SubmissionProducer: TAbiDriverRingIndex;
    SubmissionConsumer: TAbiDriverRingIndex;
    CompletionProducer: TAbiDriverRingIndex;
    CompletionConsumer: TAbiDriverRingIndex;
    Magic: LongWord;
    MajorVersion: LongWord;
    EntryCount: LongWord;
    EntryBytes: LongWord;
    SubmissionOffset: LongWord;
    CompletionOffset: LongWord;
    PoolOffset: LongWord;
    PoolBytes: LongWord;
  end;
  PAbiDriverRingHeader = ^TAbiDriverRingHeader;

  TAbiDriverRingEntry = record
    { The relay's identifier, unique per ring for the life of the relay. }
    RequestId: QWord;
    { DriverRequest*. }
    Operation: Word;
    { DriverEntry*. }
    Flags: Word;
    { The open it came from (TAbiDriverOpenClient.Context). }
    Context: LongWord;
    { When the request's class watchdog calls it a hang, in milliseconds
      since boot; 0 for none. }
    Deadline: QWord;
    Offset: QWord;
    { Control requests: the code. Completions of a read answered with a
      device's report (Offset its time): how long after it the host woke
      for it (low 32 bits) and the driver completed the read (high 32
      bits), in microseconds; 0 if not measured (the relay's latency
      stages). }
    Code: QWord;
    { Submissions: the control argument; completions: the information
      value (bytes moved, the control result). }
    Value: Int64;
    { Completions: ErrorNone or an Abi error code. }
    Status: LongInt;
    { The data, in the transfer pool. }
    BufferOffset: LongWord;
    BufferLength: LongWord;
    Reserved: LongWord;
  end;
  PAbiDriverRingEntry = ^TAbiDriverRingEntry;

  TAbiGrantResource = record
    { GrantResource*. }
    Kind: LongWord;
    Flags: LongWord;
    Length: QWord;
  end;

  TAbiGrantDescription = record
    Size: LongWord;
    ResourceCount: LongWord;
    Identifier: array[0..DriverIdentifierLength - 1] of Char;
    Resources: array[0..GrantMaximumResources - 1] of TAbiGrantResource;
  end;

  TAbiGrantInterrupt = record
    Size: LongWord;
    Index: LongWord;
    Flags: LongWord;
    Reserved: LongWord;
  end;

  TAbiGrantMemoryAccess = record
    Size: LongWord;
    Index: LongWord;
    Offset: QWord;
    { 1, 2 or 4. }
    Width: LongWord;
    Reserved: LongWord;
    Value: QWord;
  end;

  TAbiInterruptState = record
    Size: LongWord;
    Reserved: LongWord;
    Count: QWord;
  end;

  TAbiDriverServiceMessage = record
    Header: TAbiDriverMessageHeader;
    RelayId: LongWord;
    { DriverServiceStartHost: how many times it was started before. }
    Attempt: LongWord;
    { DriverServiceStartHost: DriverCheck* (the host runs with the page
      heap when DriverCheckHeap is set). }
    CheckFlags: LongWord;
    Reserved: LongWord;
    { DriverServiceHostStarted: the host's process. }
    ProcessId: QWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    { The driver library, under /lib/drivers. }
    LibraryName: array[0..DriverNameLength - 1] of Char;
    { The memory limit for the host's job. }
    MemoryLimit: QWord;
  end;

  TAbiRelayStatus = record
    RelayId: LongWord;
    { RelayState*. }
    State: LongWord;
    Generation: LongWord;
    Restarts: LongWord;
    HostProcessId: QWord;
    Submitted: QWord;
    Completed: QWord;
    Cancelled: QWord;
    Abandoned: QWord;
    Replayed: QWord;
    Violations: QWord;
    DeadlinesMissed: QWord;
    Interrupts: QWord;
    TraceOn: LongWord;
    Reserved: LongWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    DeviceName: array[0..DriverNameLength - 1] of Char;
    Rules: array[0..RelayRulesLength - 1] of Char;
    { 1.1: the device node it drives (0: none, the test device), its bus
      kind (DriverBus*), 1 if its driver is the user-mode build of a
      dual-mode driver. }
    NodeId: QWord;
    BusKind: LongWord;
    DualMode: LongWord;
    { The bus ring's transfers (USB). }
    Transfers: QWord;
    TransfersFailed: QWord;
    ReportsDropped: QWord;
    { 1.2: isochronous packets finished, and of them missed or failed. }
    IsochronousPackets: QWord;
    IsochronousPacketsLost: QWord;
    { 1.4: DriverGrant*: what its grant reaches; the bus ring's
      operations refused by the policy (an I2C transfer to another
      address, a report id not granted); GPIO calls, ACPI evaluations
      (allowed and refused) and notifications delivered. }
    GrantKinds: LongWord;
    Reserved3: LongWord;
    Refused: QWord;
    GpioCalls: QWord;
    AcpiEvaluations: QWord;
    AcpiRefused: QWord;
    Notifications: QWord;
  end;

  TAbiRelayList = record
    Count: LongWord;
    Reserved: LongWord;
    Relays: array[0..RelayMaximumListed - 1] of TAbiRelayStatus;
  end;

  TAbiRelayCommand = record
    RelayId: LongWord;
    { ControlRelayTrace: 1 on, 0 off. }
    Value: LongWord;
    { ControlRelayInject: rules as for driver.inject= (empty: none). }
    Rules: array[0..RelayRulesLength - 1] of Char;
  end;

  TAbiRelayTraceEntry = record
    { Microseconds since boot. }
    Time: QWord;
    { RelayTrace*. }
    Kind: LongWord;
    { A message kind, an operation, an interrupt's resource. }
    Detail: LongWord;
    RequestId: QWord;
    Value: Int64;
    Status: LongInt;
    Length: LongWord;
  end;

  TAbiRelayTraceRead = record
    RelayId: LongWord;
    { In: the first entry wanted (0: the oldest kept); out: the next. }
    Next: LongWord;
    Count: LongWord;
    { Entries overwritten before they were read. }
    Lost: LongWord;
    Entries: array[0..RelayTraceReadEntries - 1] of TAbiRelayTraceEntry;
  end;

  TAbiRelayClassStatistics = record
    Generation: LongWord;
    { RelayState*. }
    State: LongWord;
    Submitted: QWord;
    Completed: QWord;
    Cancelled: QWord;
    Abandoned: QWord;
    Replayed: QWord;
    Restarts: QWord;
  end;

  { A class event (DriverControlClassEvent), in the pool. }
  TAbiDriverClassEvent = record
    Size: LongWord;
    { DriverClassEvent*. }
    Kind: LongWord;
    { The kernel's time of the report the event comes from (the bus
      completion's Offset, microseconds since boot); 0 if none. }
    ReportTime: QWord;
    { Light: its level now. }
    Percent: LongWord;
    Reserved: LongWord;
    { Light: its name. }
    Name: array[0..63] of Char;
    { Gamepad: what it is (Connected), its state (Connected, State). }
    Gamepad: TAbiGamepadDescription;
    State: TAbiGamepadState;
  end;
  PAbiDriverClassEvent = ^TAbiDriverClassEvent;

  TAbiGrantUsbEndpoint = record
    { 80h set for IN. }
    Address: Byte;
    Attributes: Byte;
    MaximumPacket: Word;
    Interval: Byte;
    Reserved: array[0..2] of Byte;
  end;

  TAbiDriverSerialEvent = record
    Size: LongWord;
    { DriverSerialEvent*. }
    Kind: LongWord;
    { Published: SerialKind* and SerialCapability* (Abi.SerialPorts.inc),
      the highest speed it makes. }
    SerialKind: LongWord;
    Capabilities: LongWord;
    MaximumBaud: LongWord;
    { Status: SerialModemCts, ...Dsr, ...Ring, ...Carrier as they are
      now; SerialError* bits since the last event; 1 if everything sent
      has left the chip (0 if unknown or not). }
    ModemInputs: LongWord;
    Errors: LongWord;
    TransmitterEmpty: LongWord;
    { Published: the chip, "FT232R", "CP2102", "CDC ACM". }
    Name: array[0..31] of Char;
  end;

  TAbiUsbRawInterface = record
    Number: Byte;
    InterfaceClass: Byte;
    InterfaceSubclass: Byte;
    InterfaceProtocol: Byte;
    EndpointCount: Byte;
    { UsbRaw*. }
    Bound: Byte;
    Reserved: Word;
    { The driver's name ("" unbound; the program's process id for
      UsbRawProgram, as text). }
    Driver: array[0..23] of Char;
  end;

  TAbiUsbRawDevice = record
    Vendor: Word;
    Product: Word;
    Release: Word;
    DeviceClass: Byte;
    DeviceSubclass: Byte;
    DeviceProtocol: Byte;
    { Drivers.UsbTopology's speed. }
    Speed: Byte;
    InterfaceCount: Byte;
    ConfigurationValue: Byte;
    { Its device node (0: none). }
    NodeId: QWord;
    { "Port 1-2.4": what ControlUsbRawOpen names it by. }
    Location: array[0..31] of Char;
    Interfaces: array[0..UsbRawMaximumInterfaces - 1] of TAbiUsbRawInterface;
  end;

  TAbiUsbRawList = record
    Count: LongWord;
    Reserved: LongWord;
    Devices: array[0..UsbRawMaximumDevices - 1] of TAbiUsbRawDevice;
  end;

  TAbiUsbRawDescriptorPiece = record
    Size: LongWord;
    { In: where in the configuration descriptor the piece starts. }
    Offset: LongWord;
    { Out: the bytes that follow the record, and the descriptor's
      length. }
    Length: LongWord;
    TotalLength: LongWord;
    { In: the device ("1-2.4", TAbiUsbRawDevice.Location). }
    Location: array[0..31] of Char;
    { Out. }
    DeviceDescriptor: array[0..17] of Byte;
    Reserved: array[0..5] of Byte;
  end;

  TAbiUsbRawOpen = record
    Size: LongWord;
    InterfaceNumber: LongWord;
    { ControlUsbRawAuthorize: the process allowed (0 in ControlUsbRawOpen). }
    ProcessId: QWord;
    Location: array[0..31] of Char;
  end;

  TAbiGrantUsbDescription = record
    Size: LongWord;
    { Drivers.UsbTopology's speed. }
    Speed: LongWord;
    Vendor: Word;
    Product: Word;
    Release: Word;
    DeviceClass: Byte;
    DeviceSubclass: Byte;
    DeviceProtocol: Byte;
    InterfaceNumber: Byte;
    InterfaceClass: Byte;
    InterfaceSubclass: Byte;
    InterfaceProtocol: Byte;
    EndpointCount: Byte;
    { The report descriptor's length (0: no HID descriptor). }
    HidReportLength: Word;
    Endpoints: array[0..GrantUsbMaximumEndpoints - 1] of TAbiGrantUsbEndpoint;
    Location: array[0..31] of Char;
    { 1.2: the interfaces the grant covers besides its own (a camera's
      streaming interface), and the configuration descriptor's length
      (GET_DESCRIPTOR reads it). }
    ClaimedCount: Byte;
    Claimed: array[0..6] of Byte;
    ConfigurationLength: LongWord;
    { 1.3: GrantUsb* flags. }
    GrantFlags: LongWord;
  end;
  PAbiGrantUsbDescription = ^TAbiGrantUsbDescription;
  PAbiUsbRawList = ^TAbiUsbRawList;
  PAbiUsbRawOpen = ^TAbiUsbRawOpen;
  PAbiUsbRawDescriptorPiece = ^TAbiUsbRawDescriptorPiece;

  { An isochronous packet of a DriverUsbIsochronous* transfer, in the
    ring's pool. }
  TAbiUsbIsochronousPacket = record
    { In: where its bytes are in the stream pool, how many. }
    Offset: LongWord;
    Length: LongWord;
    { Out: the bytes moved, ErrorNone or an Abi error or
      DriverUsbPacketMissed, and the bus's frame number (1 ms, 11 bits)
      when it finished. }
    Actual: LongWord;
    Status: LongInt;
    Frame: LongWord;
    Reserved: LongWord;
  end;
  PAbiUsbIsochronousPacket = ^TAbiUsbIsochronousPacket;

  TAbiGrantUsbStream = record
    Size: LongWord;
    { In. }
    Bytes: LongWord;
    { Out: the section's handle. }
    Section: Int64;
  end;

  TAbiGrantUsbConfigurationPiece = record
    Size: LongWord;
    { In: where in the descriptor the piece starts. }
    Offset: LongWord;
    { Out: the bytes that follow the record, and the descriptor's
      length. }
    Length: LongWord;
    TotalLength: LongWord;
  end;

  TAbiGrantClassPool = record
    Size: LongWord;
    { In: the pool's serial (from the relay's request). }
    Serial: LongWord;
    { Out. }
    Section: Int64;
    Bytes: QWord;
    BufferCount: LongWord;
    BufferBytes: LongWord;
  end;

  { DriverControlCameraEvent's record. }
  TAbiDriverCameraEvent = record
    Size: LongWord;
    { DriverCameraEvent*. }
    Kind: LongWord;
    { The modes in all, the first in this event, how many here. }
    ModeTotal: LongWord;
    FirstMode: LongWord;
    ModeCount: LongWord;
    Reserved: LongWord;
    Description: TAbiCameraDescription;
    Modes: array[0..DriverCameraEventModesEach - 1] of TAbiCameraMode;
  end;
  PAbiDriverCameraEvent = ^TAbiDriverCameraEvent;

  { DriverControlCameraFill's record: the frame put in the buffer. }
  TAbiDriverCameraFrame = record
    Size: LongWord;
    BytesUsed: LongWord;
    { CameraFrame*. }
    Flags: LongWord;
    PresentationTime: LongWord;
    { The kernel's time of the bus completion that ended the frame
      (microseconds since boot, TAbiDriverRingEntry.Offset of it); 0 if
      none. }
    ReportTime: QWord;
    { The driver's counts so far (frames, bad, dropped, payloads,
      packets, bytes). }
    Statistics: TAbiCameraStatistics;
  end;
  PAbiDriverCameraFrame = ^TAbiDriverCameraFrame;

  TAbiGrantUsbRing = record
    Size: LongWord;
    SectionBytes: LongWord;
    EntryCount: LongWord;
    Reserved: LongWord;
    Section: Int64;
    { Signaled by the host after submitting (when the kernel said it
      sleeps). }
    SubmitEvent: Int64;
    { Signaled by the kernel after completing (when the host said it
      sleeps). }
    CompleteEvent: Int64;
  end;

  { One [[match]] table of a manifest: every field named must hold
    (DriverMatchAny leaves one out). }
  TAbiDriverMatch = record
    { DeviceBus* (USB only at 1.1). }
    Bus: LongWord;
    Vendor: LongWord;
    Product: LongWord;
    ReleaseLow: LongWord;
    ReleaseHigh: LongWord;
    DeviceClass: LongWord;
    DeviceSubclass: LongWord;
    DeviceProtocol: LongWord;
    InterfaceClass: LongWord;
    InterfaceSubclass: LongWord;
    InterfaceProtocol: LongWord;
    InterfaceNumber: LongWord;
    { DeviceRank*, 0 from the fields. }
    Rank: LongWord;
    Reserved: LongWord;
    { property.NAME = VALUE (empty: none): the node's property NAME must
      read VALUE. }
    PropertyName: array[0..DriverPropertyLength - 1] of Char;
    PropertyValue: array[0..DriverPropertyLength - 1] of Char;
  end;

  TAbiDriverMatchText = record
    { DriverMatchText*. }
    Kind: LongWord;
    Reserved: LongWord;
    Text: array[0..DriverMatchTextLength - 1] of Char;
  end;

  TAbiDriverAcpiFunctions = record
    { As _DSM takes it (the first three fields little endian); all zero:
      none. }
    Uuid: array[0..15] of Byte;
    Functions: QWord;
  end;

  TAbiDriverServiceDriver = record
    Header: TAbiDriverMessageHeader;
    { DriverIndex*. }
    Flags: LongWord;
    MatchCount: LongWord;
    MemoryLimit: QWord;
    Name: array[0..DriverNameLength - 1] of Char;
    Version: array[0..DriverVersionLength - 1] of Char;
    { Classes it publishes (DriverClass*), 0 ended. }
    Publishes: array[0..DriverMaximumClassDevices - 1] of LongWord;
    Matches: array[0..DriverIndexMaximumMatches - 1] of TAbiDriverMatch;
    { 1.4: the identifier each match names (Kind DriverMatchTextNone: none). }
    MatchTexts: array[0..DriverIndexMaximumMatches - 1] of TAbiDriverMatchText;
    { 1.4: the device's ACPI methods it may evaluate (four characters
      each, one after the other, the first #0 ending them), and its _DSM
      UUIDs with the functions of each (bit N: function N). }
    AcpiMethods: array[0..DriverIndexMaximumAcpiMethods * 4 - 1] of Char;
    AcpiFunctions: array[0..DriverIndexMaximumAcpiFunctions - 1] of TAbiDriverAcpiFunctions;
  end;

  TAbiDriverIndexEntry = record
    Flags: LongWord;
    MatchCount: LongWord;
    BoundCount: LongWord;
    { 1 once the driver service registered it (its package is installed). }
    Installed: LongWord;
    Name: array[0..DriverNameLength - 1] of Char;
    Version: array[0..DriverVersionLength - 1] of Char;
  end;

  TAbiDriverIndexList = record
    Count: LongWord;
    { 1 once the driver service said the index was all sent. }
    Complete: LongWord;
    Drivers: array[0..DriverIndexMaximumListed - 1] of TAbiDriverIndexEntry;
  end;

  TAbiEventLatency = record
    Name: array[0..EventLatencyNameLength - 1] of Char;
    { EventLatency*Mode. }
    Mode: LongWord;
    Reserved: LongWord;
    { Samples taken (all), and those the percentiles are of (the last
      ones kept). }
    Count: QWord;
    Kept: LongWord;
    { Microseconds. }
    Minimum: LongWord;
    Median: LongWord;
    Percentile99: LongWord;
    Percentile999: LongWord;
    Maximum: LongWord;
    Mean: LongWord;
    Reserved2: LongWord;
  end;

  TAbiEventLatencyList = record
    Count: LongWord;
    Reserved: LongWord;
    Paths: array[0..EventLatencyMaximumPaths - 1] of TAbiEventLatency;
  end;

  { --- 1.4 records ---------------------------------------------------- }

  TAbiGrantI2cDescription = record
    Size: LongWord;
    { DriverI2c* flags. }
    Flags: LongWord;
    Address: Word;
    { The addresses the grant reaches (1.7): 1, or what
      ControlGrantI2cClaimAddresses claimed. }
    AddressCount: Word;
    { Hertz, as the firmware set it; the kernel keeps the bus at it. }
    Speed: LongWord;
    { DriverI2cFunction*: what the controller can carry out. }
    Functionality: LongWord;
    { The most one transfer moves. }
    MaximumTransfer: LongWord;
    { The controller ("i801", "designware") and the bus's name. }
    BusName: array[0..31] of Char;
    { The client's name (Linux's i2c_client name: a PRP0001 device's
      compatible after the comma, else the ACPI id). }
    ClientName: array[0..31] of Char;
    { The device's ACPI path ("\_SB_.EEP0"). }
    AcpiPath: array[0..63] of Char;
    GpioLineCount: LongWord;
    InterruptCount: LongWord;
  end;

  TAbiGrantGpioLine = record
    { GrantGpio*. }
    Kind: LongWord;
    { GrantGpio* flags. }
    Flags: LongWord;
    { The pin on its controller (for the log), and for an interrupt line
      its resource in TAbiGrantDescription (ControlGrantConnectInterrupt). }
    Pin: LongWord;
    Resource: LongWord;
    { Hundredths of a millisecond. }
    Debounce: LongWord;
    Reserved: LongWord;
    Controller: array[0..31] of Char;
  end;

  TAbiGrantGpioDescription = record
    Size: LongWord;
    Count: LongWord;
    Lines: array[0..GrantMaximumGpioLines - 1] of TAbiGrantGpioLine;
  end;

  TAbiGrantGpioAccess = record
    Size: LongWord;
    { The line, as ControlGrantGpioDescribe lists it. }
    Index: LongWord;
    { ControlGrantGpioDirection: 1 an output, 0 an input. }
    Output: LongWord;
    { The level (1 high, 0 low; as the pin is, not as active-low says). }
    Value: LongWord;
  end;

  { Followed by ArgumentLength bytes in, ResultLength bytes out. }
  TAbiGrantAcpiEvaluate = record
    Size: LongWord;
    { '_DSM' or a method the manifest lists, of the device's own scope. }
    Method: array[0..3] of Char;
    { _DSM: its UUID, revision and function. }
    Uuid: array[0..15] of Byte;
    Revision: LongWord;
    FunctionIndex: LongWord;
    { The argument (a _DSM's in a package of one; none: an empty
      package). GrantAcpi*. }
    ArgumentKind: LongWord;
    ArgumentLength: LongWord;
    ArgumentInteger: QWord;
    { Out. }
    ResultKind: LongWord;
    ResultLength: LongWord;
    ResultInteger: QWord;
  end;

  TAbiGrantAcpiNotifications = record
    Size: LongWord;
    Count: LongWord;
    { Notifications that found the list full (dropped). }
    Lost: LongWord;
    Reserved: LongWord;
    Values: array[0..GrantAcpiMaximumNotifications - 1] of LongWord;
  end;

  TAbiGrantPower = record
    Size: LongWord;
    { GrantPower*. }
    State: LongWord;
  end;

  TAbiGrantHidDescription = record
    Size: LongWord;
    { The transport (HID's bus numbers: 3 USB, 5 Bluetooth, 18h I2C). }
    BusType: LongWord;
    Vendor: Word;
    Product: Word;
    Version: Word;
    Reserved: Word;
    DescriptorLength: LongWord;
    { The granted collection's usage (page in the high 16 bits). }
    Application: LongWord;
    MaximumInput: LongWord;
    { 1 if the device numbers its reports. }
    NumberedReports: LongWord;
    { The report ids granted (bit N of byte N div 8: id N). }
    ReportIds: array[0..31] of Byte;
    Location: array[0..31] of Char;
  end;

  TAbiDriverSensorChannel = record
    { IIO's channel name ("illuminance", "temp", "accel_x"). }
    Name: array[0..DriverSensorNameLength - 1] of Char;
    { in_<name>_scale as text ("0.001"). }
    Scale: array[0..15] of Char;
  end;

  { DriverControlSensorEvent's record. }
  TAbiDriverSensorEvent = record
    Size: LongWord;
    { DriverSensorEvent*. }
    Kind: LongWord;
    { The kernel's time of the report it comes from (microseconds since
      boot); 0 if none. }
    ReportTime: QWord;
    { Published: the IIO device's name ("als"), its channels, its
      sampling (milli-hertz, 0 unknown); 1 if it is an ambient light
      sensor whose channel 0 is illuminance in thousandths of a lux. }
    Name: array[0..DriverSensorNameLength - 1] of Char;
    ChannelCount: LongWord;
    SamplingMilliHertz: LongWord;
    AmbientLight: LongWord;
    { Reading: the channels read (bit N: channel N). }
    Mask: LongWord;
    Channels: array[0..DriverSensorMaximumChannels - 1] of TAbiDriverSensorChannel;
    Values: array[0..DriverSensorMaximumChannels - 1] of Int64;
  end;
  PAbiDriverSensorEvent = ^TAbiDriverSensorEvent;

  TAbiRelayGpioSimulator = record
    Pin: LongWord;
    { In: the level to pull it to, -1 to leave it. }
    Value: LongInt;
    { Out: its level, 1 if a driver made it an output, 1 if its
      interrupt is connected. }
    Level: LongWord;
    Output: LongWord;
    Connected: LongWord;
    Reserved: LongWord;
  end;
  PAbiRelayGpioSimulator = ^TAbiRelayGpioSimulator;

  { TAbiGrantI2cAddresses (1.7). }
  TAbiGrantI2cAddresses = record
    Size: LongWord;
    { In: the addresses in all, the grant's own the first (1 to
      DriverI2cMaximumAddresses); address N is the grant's own plus
      (N shl Shift) (at24's bank_addr_shift: 0 for most chips, 2 for a
      24c1025). }
    Count: LongWord;
    Shift: LongWord;
    Reserved: LongWord;
    { Out: the addresses, by index. }
    Addresses: array[0..DriverI2cMaximumAddresses - 1] of Word;
  end;
  PAbiGrantI2cAddresses = ^TAbiGrantI2cAddresses;

{ --- 1.5: PCI grants (U5) --- }

const
  { TAbiDriverAddDevice.BusKind (1.5): one PCI function whose registers,
    interrupts and DMA the driver drives itself, through the kernel's
    checks (ControlGrantPci*, ControlGrantMapMemory, ControlGrantPort*,
    ControlGrantEnable*, ControlGrant*Dma, ControlGrantResetDevice).
    Its description's resources are by place: 0 to 5 its BARs (Kind 0
    for a BAR it does not have and the upper half of a 64-bit one),
    GrantPciMessageResource its message interrupt (MSI-X table entry 0,
    else MSI; Kind 0 without either) and GrantPciLineResource its INTx
    line (level triggered: masked with the command register's interrupt
    disable bit until acknowledged; Kind 0 if it has none). }
  DriverBusPciFunction = 4;
  GrantPciMessageResource = 6;
  GrantPciLineResource = 7;
  GrantPciBarCount = 6;

  { TAbiRelayStatus.GrantKinds and TAbiDeviceBinding.GrantKinds (1.5). }
  DriverGrantPci = $0080;
  DriverGrantDma = $0100;
  DriverGrantPorts = $0200;

  { TAbiGrantResource.Flags of a PCI BAR (1.5). }
  GrantResourcePrefetchable = $04;
  GrantResource64Bit = $08;

  { Classes (1.5). }
  { A hardware random number generator: the relay registers an entropy
    source (Io.EntropySources) whose reads are DriverControlRandomFill
    reads the driver fills with random bytes. }
  DriverClassRandom = 9;
  { Input (keys, buttons, relative and absolute pointers, wheels): the
    driver says what it is and hands events up with input reports
    (DriverControlInputEvent reads the relay keeps posted); the relay
    feeds them to the kernel's input (Io.InputEvents) as a keyboard and
    a pointing device of their own. }
  DriverClassInput = 10;
  { A block device (a disk: an SD card): the driver publishes it with a
    block event (DriverControlBlockEvent: its block size, count, a
    medium's identity), and answers reads and writes at byte offsets
    (Offset, whole blocks, at most a pool slot each: the relay splits
    the block layer's requests) and flushes (DriverControlBlockFlush).
    Requests outstanding when the driver fails are sent again to the
    next instance. }
  DriverClassBlock = 11;

  { Class requests (1.5). }
  { A random number read: fill the buffer (Value: the bytes given). }
  DriverControlRandomFill = 1240;
  { An input report (TAbiDriverInputReport), completed when the driver
    has something to say. }
  DriverControlInputEvent = 1241;
  { A block event (TAbiDriverBlockEvent): the disk published, its
    medium gone or changed. }
  DriverControlBlockEvent = 1242;
  { Writes so far on the medium for good (a control request without a
    buffer). }
  DriverControlBlockFlush = 1243;
  { Input (1.6): the keyboard's lock lights now, a control request
    without a buffer (Value: DriverInputLight* bits) to a device
    published with DriverInputLights. Sent when the lights change (a
    lock key pressed on the device's keyboard), once it is published and
    again after a restart; one at a time, the newest state replacing a
    waiting one. The device's other lights are not named. }
  DriverControlInputLights = 1244;

  { DriverControlInputLights' Value: bit N is Linux's LED code N. }
  DriverInputLightNumLock = $0001;
  DriverInputLightCapsLock = $0002;
  DriverInputLightScrollLock = $0004;

  { TAbiDriverInputReport.Kind. }
  { Published: what the device has (InputCapability*), its name and
    its absolute axes' ranges. }
  DriverInputPublished = 1;
  { Events: Count events, then the device's report ends (Linux's
    EV_SYN/SYN_REPORT, which is not sent itself). }
  DriverInputEvents = 2;
  { TAbiDriverInputReport.Capabilities. }
  DriverInputKeys = $0001;
  DriverInputRelative = $0002;
  DriverInputAbsolute = $0004;
  DriverInputButtons = $0008;
  DriverInputWheel = $0010;
  { The device has lock lights (1.6; Linux's EV_LED, LED_NUML, LED_CAPSL
    or LED_SCROLLL); the relay sends their state with
    DriverControlInputLights. }
  DriverInputLights = $0020;
  DriverInputNameLength = 64;
  DriverInputMaximumEvents = 32;
  { TAbiDriverInputEventItem.Kind, Linux's event types (EV_KEY, EV_REL,
    EV_ABS); Code is Linux's code (KEY_*, BTN_*, REL_*, ABS_*). }
  DriverInputEventKey = 1;
  DriverInputEventRelative = 2;
  DriverInputEventAbsolute = 3;

  { TAbiDriverBlockEvent.Kind. }
  DriverBlockPublished = 1;
  { The medium went (a card taken out): requests fail with ErrorNoDevice
    until a medium is published again. }
  DriverBlockMediumGone = 2;
  { TAbiDriverBlockEvent.Flags. }
  DriverBlockReadOnly = $0001;
  DriverBlockRemovable = $0002;
  DriverBlockModelLength = 40;

  { --- PCI grant calls (1.5) ------------------------------------------ }

  { TAbiGrantPciDescription out. }
  ControlGrantPciDescribe = 1160;
  { TAbiGrantPciConfig: Width bytes (1, 2, 4) at Offset of the
    function's configuration space, aligned. Reads: anywhere in it.
    Writes: as the kernel's policy allows (PCI grant policy below);
    refused ones fail with ErrorAccessDenied. }
  ControlGrantPciReadConfig = 1161;
  ControlGrantPciWriteConfig = 1162;
  { TAbiGrantMapMemory: maps Length bytes from Offset (whole pages) of
    a memory BAR into the caller, uncached or write-combining; Address
    out. A BAR that shares a page with another function's registers is
    not mappable (ControlGrantReadMemory and ControlGrantWriteMemory
    reach it), nor are the pages of its MSI-X table and pending bits
    (ErrorAccessDenied). The mapping is redirected to a page of nothing
    when the device is fenced. }
  ControlGrantMapMemory = 1163;
  { TAbiGrantMemoryAccess on an I/O BAR (a ports resource): Width bytes
    at Offset within it. }
  ControlGrantPortRead = 1164;
  ControlGrantPortWrite = 1165;
  { TAbiGrantPortScript: up to GrantPortScriptMaximum steps run by the
    kernel in one call (reads, writes, waits for bits), each checked
    against its resource. }
  ControlGrantPortScript = 1166;
  { TAbiGrantPciEnable: memory and I/O decoding (GrantEnableMemory,
    GrantEnablePorts; the bits clear turn them off). }
  ControlGrantEnableDevice = 1167;
  { TAbiGrantPciEnable: bus mastering on (GrantEnableBusMaster) or off.
    Refused until the grant has DMA (a translated domain of its own,
    or unconfined DMA where the setting allows it). }
  ControlGrantEnableDma = 1168;
  { TAbiGrantDmaBuffer: Bytes (whole pages, at most
    GrantDmaMaximumBytes a buffer, GrantDmaMaximumTotal in all) of
    zeroed memory the device reaches at DeviceAddress (out); the handle
    of a section of it is returned, which the host maps. The pages are
    the relay's: they stay mapped for the device until
    ControlGrantFreeDma, or the device is reset after the host ends. }
  ControlGrantAllocateDma = 1169;
  { TAbiGrantDmaBuffer: the buffer at DeviceAddress unmapped for the
    device (the IOMMU's caches invalidated) and given back. }
  ControlGrantFreeDma = 1170;
  { TAbiGrantPciReset: the function reset (its strongest method the
    kernel knows; Method out, PciResetMethod*), its configuration
    restored; bus mastering is off after it. }
  ControlGrantResetDevice = 1171;

  { TAbiGrantPciDescription.MessageKind. }
  GrantPciMessageNone = 0;
  GrantPciMessageMsi = 1;
  GrantPciMessageMsix = 2;
  { TAbiGrantPciDescription.DmaMode. }
  { The grant has no DMA (the driver's policy did not ask, or it was
    refused: DmaRefusal says why). }
  GrantDmaNone = 0;
  { Buffers in an IOMMU domain of the host's own (translated; nothing
    else is reachable). }
  GrantDmaTranslated = 1;
  { No IOMMU translates the function's DMA: device addresses are bus
    addresses of the relay's pages; the device is not DMA-isolated
    (Drivers/DmaWithoutIommu, driver.dma-without-iommu=unconfined). }
  GrantDmaUnconfined = 2;
  { TAbiGrantPciDescription.DmaRefusal. }
  GrantDmaRefusedNotAsked = 1;
  GrantDmaRefusedNoIommu = 2;
  GrantDmaRefusedNoInterruptRemapping = 3;
  GrantDmaRefusedSharedGroup = 4;
  GrantDmaRefusedNoDomain = 5;
  { TAbiGrantPciDescription.Flags. }
  GrantPciExpress = $0001;
  GrantPciCanReset = $0002;

  { TAbiGrantMapMemory.Flags. }
  GrantMapWriteCombining = $0001;
  { TAbiGrantPciEnable.Flags. }
  GrantEnableMemory = $0001;
  GrantEnablePorts = $0002;
  GrantEnableBusMaster = $0001;
  { TAbiGrantDmaBuffer.Flags. }
  { The device only reads it. }
  GrantDmaDeviceReadOnly = $0001;
  { Below 4 GiB (a 32-bit DMA engine; also the default when the
    function's DMA attributes limit it). }
  GrantDma32Bit = $0002;
  GrantDmaMaximumBytes = 4 * 1024 * 1024;
  GrantDmaMaximumTotal = 16 * 1024 * 1024;
  GrantDmaMaximumBuffers = 64;

  { TAbiGrantPortStep.Kind. }
  GrantPortStepRead = 1;
  GrantPortStepWrite = 2;
  { Read until (value and Mask) = Value, or the script's time-out. }
  GrantPortStepWaitFor = 3;
  GrantPortScriptMaximum = 32;
  GrantPortScriptMaximumMicroseconds = 10000;

  { TAbiGrantPciReset.Method: as Io.PciReset's TPciResetMethod, plus 1. }
  GrantPciResetNone = 0;

  { --- PCI grant policy (the driver index) ---------------------------- }

  { Service to kernel, after the driver's DriverServiceRegisterDriver: a
    PCI driver's grant policy from its manifest's [grant]
    (TAbiDriverServicePciPolicy). }
  DriverServiceRegisterPciPolicy = 6;

  { TAbiDriverServicePciPolicy.Rights. }
  { The grant may have DMA. }
  DriverPciRightDma = $0001;
  { It may reach I/O BARs. }
  DriverPciRightPorts = $0002;
  { It may change the PCIe link's ASPM and clock request bits (Link
    Control bits 0, 1 and 8). }
  DriverPciRightAspm = $0004;
  { It may turn the device's LTR mechanism on (Device Control 2 bit 10). }
  DriverPciRightLtr = $0008;
  DriverPciRightsKnown = $000F;
  DriverPciMaximumConfigRanges = 8;

type
  TAbiGrantPciDescription = record
    Size: LongWord;
    Flags: LongWord;
    VendorId: Word;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    ClassCode: Byte;
    Subclass: Byte;
    ProgrammingInterface: Byte;
    Revision: Byte;
    Segment: Word;
    Bus: Byte;
    Device: Byte;
    FunctionNumber: Byte;
    Reserved0: array[0..2] of Byte;
    { 256 or 4096. }
    ConfigurationBytes: LongWord;
    { GrantPciMessage*; MSI-X's table and pending bits (BAR, offset,
      bytes). }
    MessageKind: LongWord;
    MsixTableBar: LongWord;
    MsixTableOffset: LongWord;
    MsixTableBytes: LongWord;
    MsixPendingBar: LongWord;
    MsixPendingOffset: LongWord;
    MsixPendingBytes: LongWord;
    { GrantDma*; GrantDmaRefused* when none. }
    DmaMode: LongWord;
    DmaRefusal: LongWord;
    { The first device address the function cannot put out (0: none). }
    DmaAddressLimit: QWord;
    { The reset methods it has (bit N: Io.PciReset's method N). }
    ResetMethods: LongWord;
    Reserved1: LongWord;
  end;
  PAbiGrantPciDescription = ^TAbiGrantPciDescription;

  TAbiGrantPciConfig = record
    Size: LongWord;
    Width: LongWord;
    Offset: LongWord;
    Reserved: LongWord;
    Value: QWord;
  end;

  TAbiGrantMapMemory = record
    Size: LongWord;
    Index: LongWord;
    Offset: QWord;
    Length: QWord;
    Flags: LongWord;
    Reserved: LongWord;
    Address: QWord;
  end;

  TAbiGrantPortStep = record
    { GrantPortStep*. }
    Kind: Byte;
    Width: Byte;
    { The ports resource (a BAR's place). }
    Index: Byte;
    Reserved: Byte;
    Offset: LongWord;
    Value: LongWord;
    Mask: LongWord;
  end;

  TAbiGrantPortScript = record
    Size: LongWord;
    Count: LongWord;
    { How long a wait step may take in all (at most
      GrantPortScriptMaximumMicroseconds). }
    TimeoutMicroseconds: LongWord;
    { Out: the step that failed (its wait timed out), Count if none. }
    Failed: LongWord;
    Steps: array[0..GrantPortScriptMaximum - 1] of TAbiGrantPortStep;
    { Out: each read step's value. }
    Results: array[0..GrantPortScriptMaximum - 1] of LongWord;
  end;

  TAbiGrantPciEnable = record
    Size: LongWord;
    Flags: LongWord;
  end;

  TAbiGrantDmaBuffer = record
    Size: LongWord;
    Flags: LongWord;
    Bytes: QWord;
    DeviceAddress: QWord;
  end;

  TAbiGrantPciReset = record
    Size: LongWord;
    Method: LongWord;
  end;

  TAbiDriverInputAxis = record
    Minimum: LongInt;
    Maximum: LongInt;
  end;

  TAbiDriverInputEventItem = record
    { DriverInputEvent*. }
    Kind: Word;
    Code: Word;
    Value: LongInt;
  end;

  { An input report (DriverControlInputEvent), in the pool. }
  TAbiDriverInputReport = record
    Size: LongWord;
    { DriverInput*. }
    Kind: LongWord;
    ReportTime: QWord;
    { Published. }
    Capabilities: LongWord;
    Reserved: LongWord;
    Name: array[0..DriverInputNameLength - 1] of Char;
    { ABS_X and ABS_Y's ranges. }
    AxisX: TAbiDriverInputAxis;
    AxisY: TAbiDriverInputAxis;
    { Events. }
    Count: LongWord;
    Reserved2: LongWord;
    Events: array[0..DriverInputMaximumEvents - 1] of TAbiDriverInputEventItem;
  end;
  PAbiDriverInputReport = ^TAbiDriverInputReport;

  { A block event (DriverControlBlockEvent), in the pool. }
  TAbiDriverBlockEvent = record
    Size: LongWord;
    { DriverBlock*. }
    Kind: LongWord;
    BlockBytes: LongWord;
    { DriverBlock* flags. }
    Flags: LongWord;
    BlockCount: QWord;
    { A removable medium's identity (an SD card's CID folded), 0 if
      none. }
    MediumIdentity: QWord;
    Model: array[0..DriverBlockModelLength - 1] of Char;
  end;
  PAbiDriverBlockEvent = ^TAbiDriverBlockEvent;

  TAbiDriverPciConfigRange = record
    First: Word;
    Last: Word;
  end;

  TAbiDriverServicePciPolicy = record
    Header: TAbiDriverMessageHeader;
    Name: array[0..DriverNameLength - 1] of Char;
    { DriverPciRight*. }
    Rights: LongWord;
    RangeCount: LongWord;
    { Configuration space ranges the driver may write (vendor-specific
      registers), each within 0x40 to 0xFFF. }
    Ranges: array[0..DriverPciMaximumConfigRanges - 1] of TAbiDriverPciConfigRange;
  end;
  PAbiDriverServicePciPolicy = ^TAbiDriverServicePciPolicy;
