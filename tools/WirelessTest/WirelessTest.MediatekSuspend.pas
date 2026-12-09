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
  The MediaTek driver's suspend commands against mt76's layouts: the
  suspend mode, the Wake-on-WLAN control with its GPIO record, the host
  interface's suspend.
}
unit WirelessTest.MediatekSuspend;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekSuspend;

implementation

uses
  SysUtils,
  TestChecks,
  MediatekWireless.Messages,
  MediatekWireless.SuspendCommands;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..63] of Byte;

procedure TestMediatekSuspend;
var
  Length: Integer;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildSuspendMode(@Buffer[0], 0, True, 1, True);
  Check((Length = MtkSize_mt76_connac_mcu_set_suspend_mode_req) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_suspend_mode_req_suspend_tlv) = 0) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_suspend_mode_req_suspend_tlv + 2) =
    MtkSize_mt76_connac_suspend_tlv) and
    (Buffer[MtkAt_mt76_connac_mcu_set_suspend_mode_req_suspend_tlv_enable] = 1) and
    (Buffer[MtkAt_mt76_connac_mcu_set_suspend_mode_req_suspend_tlv_mdtim] = 1) and
    (Buffer[MtkAt_mt76_connac_mcu_set_suspend_mode_req_suspend_tlv_wow_suspend] = 1),
    'UNI_SUSPEND_MODE_SETTING (mt76_connac_mcu_set_suspend_mode)');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildWakeControl(@Buffer[0], 0, True, WakeOnMagicPacket or WakeOnDisconnect or WakeOnBeaconLost);
  Check((Length = MtkSize_mt76_connac_mcu_set_wow_ctrl_req) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv) = 1) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv + 2) = MtkSize_mt76_connac_wow_ctrl_tlv) and
    (Buffer[MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv_cmd] = 1) and
    (Buffer[MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv_trigger] = $15) and
    (Buffer[MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv_wakeup_hif] = 2) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_wow_ctrl_req_gpio_tlv) = 2) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_wow_ctrl_req_gpio_tlv + 2) =
    MtkSize_mt76_connac_wow_gpio_param_tlv) and
    (Buffer[MtkAt_mt76_connac_mcu_set_wow_ctrl_req_gpio_tlv_gpio_pin] = $FF),
    'the WoW control and GPIO records (mt76_connac_mcu_set_wow_ctrl: magic, disconnect, beacon loss, PCIe)');
  BuildWakeControl(@Buffer[0], 0, False, 0);
  Check(Buffer[MtkAt_mt76_connac_mcu_set_wow_ctrl_req_wow_ctrl_tlv_cmd] = 2, 'stopping it');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildHifSuspend(@Buffer[0], True);
  Check((Length = MtkSize_mt76_connac_mcu_set_hif_suspend_req) and
    (Buffer[MtkAt_mt76_connac_mcu_set_hif_suspend_req_hdr_hif_type] = 2) and
    (GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_set_hif_suspend_req_hif_suspend + 2) = 12) and
    (Buffer[MtkAt_mt76_connac_mcu_set_hif_suspend_req_hif_suspend_suspend] = 1),
    'HIF_CTRL''s suspend (mt76_connac_mcu_set_hif_suspend, PCIe)');
end;

end.
