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
}

{
  The registers of Synopsys' DesignWare I2C controller (DW_apb_i2c), as
  its databook lays them out (and FreeBSD's and OpenBSD's dwiic drivers
  name them): 32-bit registers, offsets below.

  The data and command register takes a byte to write, or bit 8 for a
  byte to read; bit 9 ends the transfer with a stop after that byte,
  bit 10 starts it with a repeated start. Reading it takes a received
  byte. The interrupt bits are the same in the status, mask and raw
  status registers. When the controller gives a transfer up (no answer
  at the address, a byte refused, arbitration lost) it says why in the
  abort source register and flushes its FIFOs.
}
unit Drivers.DesignWareI2cRegisters;

{$mode objfpc}

interface

const
  DwControl = $00;
  DwTargetAddress = $04;
  DwDataCommand = $10;
  DwStandardHighCount = $14;
  DwStandardLowCount = $18;
  DwFastHighCount = $1C;
  DwFastLowCount = $20;
  DwInterruptStatus = $2C;
  DwInterruptMask = $30;
  { IC_SMBUS_INTR_MASK: i2c_dw_init masks the SMBus interrupts (firmware may
    leave IC_SMBUS on; nothing serves them). }
  DwSmbusInterruptMask = $CC;
  DwRawInterruptStatus = $34;
  DwReceiveThreshold = $38;
  DwTransmitThreshold = $3C;
  DwClearInterrupts = $40;
  DwClearAbort = $54;
  DwClearStop = $60;
  DwEnable = $6C;
  DwStatus = $70;
  DwTransmitLevel = $74;
  DwReceiveLevel = $78;
  DwSdaHold = $7C;
  DwAbortSource = $80;
  DwEnableStatus = $9C;
  DwComponentParameters = $F4;
  DwComponentVersion = $F8;
  DwComponentType = $FC;

  DwComponentTypeValue = $44570140;
  { Version 1.11a ("111*"): the SDA hold register exists. }
  DwVersionWithSdaHold = $3131312A;

  { DwControl }
  DwControlMaster = $0001;
  DwControlSpeedStandard = $0002;
  DwControlSpeedFast = $0004;
  DwControlSpeedMask = $0006;
  DwControlRestartEnable = $0020;
  DwControlTargetDisable = $0040;

  { DwDataCommand }
  DwCommandRead = $100;
  DwCommandStop = $200;
  DwCommandRestart = $400;

  { DwEnable }
  DwEnableController = $1;
  DwEnableAbort = $2;

  { DwStatus }
  DwStatusActivity = $01;
  DwStatusTransmitNotFull = $02;
  DwStatusTransmitEmpty = $04;
  DwStatusReceiveNotEmpty = $08;
  DwStatusMasterActivity = $20;

  { Interrupt bits }
  DwInterruptReceiveUnder = $0001;
  DwInterruptReceiveOver = $0002;
  DwInterruptReceiveFull = $0004;
  DwInterruptTransmitOver = $0008;
  DwInterruptTransmitEmpty = $0010;
  DwInterruptAbort = $0040;
  DwInterruptActivity = $0100;
  DwInterruptStop = $0200;
  DwInterruptStart = $0400;

  { DwAbortSource }
  DwAbortAddressNoAnswer = $0001;
  DwAbortTenBitFirstNoAnswer = $0002;
  DwAbortTenBitSecondNoAnswer = $0004;
  DwAbortDataRefused = $0008;
  DwAbortArbitrationLost = $1000;
  DwAbortByUser = $10000;

implementation

end.
