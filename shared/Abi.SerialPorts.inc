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
  The requests of CallControlHandle on a serial port (/dev/serial1,
  /dev/serial2...; Drivers.SerialPorts). Included at the end of
  Abi.SystemCalls.inc.

  A port has one opener for data at a time: an open with OpenRead or
  OpenWrite takes it (ErrorBusy while another has it). An open with
  neither only asks: ControlSerialGetInformation, ControlSerialGetAddress,
  ControlSerialGetSettings and ControlSerialGetModemStatus work on it,
  everything else is ErrorAccessDenied. /dev/serial0 is the console's
  port, which the kernel keeps (its log and the console's input): it is
  always busy.

  Reads take what has arrived, at least one byte: they wait for the
  first byte at most the read timeout (ErrorTimedOut once it passed).
  Writes queue everything given, waiting for room at most the write
  timeout (then they return what was queued, or ErrorTimedOut if
  nothing was). Both timeouts start infinite, belong to the open, and
  ControlSetNonBlocking (1) makes both fail with ErrorWouldBlock
  instead of waiting. A handle is ready for CallWaitForHandles while
  received bytes wait.

  The line settings travel as one QWord (SerialLineSettings packs and
  unpacks it): the speed in bits 0-31, the data bits (5-8) in 32-35,
  the parity (SerialParity*) in 36-38, the stop bits (SerialStopBits*)
  in 39-40 and the flow control (SerialFlow*) in 41-42.
}

const
  { The settings, packed. A port keeps them from one open to the next;
    the first open finds 115200 baud, 8 data bits, no parity, one stop
    bit, no flow control. ErrorUnsupported for a speed the port's clock
    cannot make within 3 %, or a format the UART does not have. }
  ControlSerialGetSettings = 400;
  ControlSerialSetSettings = 401;
  { SerialModem* bits: the inputs (CTS, DSR, RI, DCD) as the port sees
    them now, and the outputs (DTR, RTS) as set. }
  ControlSerialGetModemStatus = 402;
  { Sets the outputs: the argument is the SerialModemDtr and
    SerialModemRts bits to change shl 8, or their new values. With RTS/CTS
    flow control the driver drives RTS itself (ErrorBusy). }
  ControlSerialSetModemLines = 403;
  { Argument 1 sends a break (holds the line at space) until argument 0. }
  ControlSerialSetBreak = 404;
  { Drops what waits: SerialPurgeReceive, SerialPurgeTransmit or both. }
  ControlSerialPurge = 405;
  { Waits until everything written has left the UART, at most the
    argument in milliseconds (InfiniteWait: no limit); ErrorTimedOut. }
  ControlSerialDrain = 406;
  { Received bytes waiting to be read, or bytes waiting to be sent
    shl 32. }
  ControlSerialGetQueueCounts = 407;
  { The read timeout in milliseconds, or the write timeout shl 32;
    SerialTimeoutInfinite (or more) in either half for no limit. }
  ControlSerialSetTimeouts = 408;
  ControlSerialGetTimeouts = 409;
  { SerialError* bits of what went wrong since the last call (which
    forgets them). }
  ControlSerialTakeErrors = 410;
  { What the port is: its kind (SerialKind*) in bits 0-7, the
    SerialCapability* bits from bit 8 on. }
  ControlSerialGetInformation = 411;
  { Where its registers are: an I/O port (SerialCapabilityPortIo) or a
    physical address. }
  ControlSerialGetAddress = 412;
  { Argument 1 turns the UART's own loopback on (what is sent is
    received, the modem outputs drive the inputs: DTR to DSR, RTS to
    CTS), 0 off. For tests without wiring. }
  ControlSerialSetLoopback = 413;

  { About 24.8 days: a timeout this long or longer is no limit. }
  SerialTimeoutInfinite = $7FFFFFFF;

  SerialParityNone = 0;
  SerialParityOdd = 1;
  SerialParityEven = 2;
  SerialParityMark = 3;
  SerialParitySpace = 4;

  SerialStopBitsOne = 0;
  { Only with 5 data bits (a 16550's second stop bit then). }
  SerialStopBitsOneAndHalf = 1;
  SerialStopBitsTwo = 2;

  SerialFlowNone = 0;
  { RTS/CTS: sending pauses while CTS is off, and RTS goes off while the
    receive buffer is nearly full. }
  SerialFlowRtsCts = 1;

  { Modem lines (ControlSerialGetModemStatus, ControlSerialSetModemLines). }
  SerialModemDtr = $01;
  SerialModemRts = $02;
  SerialModemCts = $10;
  SerialModemDsr = $20;
  SerialModemRing = $40;
  SerialModemCarrier = $80;

  SerialPurgeReceive = $01;
  SerialPurgeTransmit = $02;

  { ControlSerialTakeErrors. }
  { The UART received a byte before the last was taken (a hardware
    overrun: the byte is lost). }
  SerialErrorOverrun = $01;
  SerialErrorParity = $02;
  SerialErrorFraming = $04;
  { A break arrived. }
  SerialErrorBreak = $08;
  { The receive buffer was full: bytes were dropped (nobody read them in
    time). }
  SerialErrorBufferFull = $10;

  { Kinds of UART. }
  SerialKind8250 = 1;
  SerialKind16550 = 2;
  SerialKindPl011 = 3;
  { A Synopsys DesignWare APB UART (16550 compatible). }
  SerialKindDesignWare = 4;
  { USB serial adapters, driven from user mode through the relay
    (Relay.SerialClass, the usb-serial driver package): CDC ACM (modems,
    microcontroller boards), FTDI, Silicon Labs CP210x, WCH CH340/CH341,
    Prolific PL2303. ControlSerialGetAddress answers the device node. }
  SerialKindUsbCdcAcm = 5;
  SerialKindUsbFtdi = 6;
  SerialKindUsbCp210x = 7;
  SerialKindUsbCh34x = 8;
  SerialKindUsbPl2303 = 9;

  { Capabilities. }
  { Its registers are I/O ports (ControlSerialGetAddress). }
  SerialCapabilityPortIo = $01;
  { Received bytes arrive by interrupt; otherwise the port is polled
    every millisecond while open (fast lines may lose bytes). }
  SerialCapabilityInterrupts = $02;
  { RTS/CTS flow control (SerialFlowRtsCts). }
  SerialCapabilityFlowControl = $04;
  { The speed can be set (the UART's clock is known). }
  SerialCapabilitySetSpeed = $08;
  { The modem lines exist. }
  SerialCapabilityModemLines = $10;
  { The loopback of ControlSerialSetLoopback. }
  SerialCapabilityLoopback = $20;
  { A USB adapter: bytes move in USB transfers (a millisecond or more
    apart), and the device may be unplugged (then every call fails
    ErrorNoDevice). }
  SerialCapabilityUsb = $40;
