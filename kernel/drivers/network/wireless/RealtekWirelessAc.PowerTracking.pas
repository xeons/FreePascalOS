{@HEADER}
{
  The RTL8821C's thermal power tracking (rtw88's rtw8821c.c and phy.c):

    - rtw8821c_pwrtrack_init: the OFDM swing index the channel's BB swing
      chose (24 if none of rtw8821c_txscale_tbl), the thermal average
      reset, thermal_meter_k from the efuse;
    - rtw8821c_pwr_track, from the watchdog: one round triggers the
      thermal meter (RF 0x42 bits 17:16 = 3), the next reads it
      (rtw8821c_phy_pwrtrack): ewma_thermal (precision 10, weight 4),
      the efuse's difference, the delta power index from the type 0
      swing tables (rtw_phy_config_swing_table for the centre channel and
      dm_info->tx_rate), rtw8821c_pwrtrack_set (TX AGC index 0xC94 bits
      6:1 and the swing 0xC1C bits 31:21), and an IQK when the average
      moved 8 from the last one (rtw_phy_pwrtrack_need_iqk).

  efuse->power_track_type is never set by rtw88, so type 0 always.
}
unit RealtekWirelessAc.PowerTracking;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ rtw8821c_pwrtrack_init (after the tables and every channel's BB swing). }
procedure InitializePowerTracking(Device: PAcDevice);
{ rtw8821c_pwr_track. }
procedure TrackPower(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.TransmitPower,
  RealtekWirelessAc.Phy;

{$I RealtekWirelessAc.PowerTrack8821c.inc}

const
  TransmitScaleCount = Length(Rtl8821cTransmitScale);
  { RTW_PWR_TRK_TBL_SZ, the 8821C's max_power_index and iqk_threshold. }
  PowerTrackTableSize = 30;
  MaximumPowerIndex = $3F;
  IqkThreshold = 8;
  { DECLARE_EWMA(thermal, 10, 4). }
  ThermalPrecision = 10;
  ThermalWeightShift = 2;

function SwingIndex(Device: PAcDevice): Byte;
var
  Swing: LongWord;
  Index: Integer;
begin
  Swing := ReadMask32(Device, RegTxscaleA, $FFE00000);
  for Index := 0 to TransmitScaleCount - 1 do
    if Swing = Rtl8821cTransmitScale[Index] then
      Exit(Index);
  Result := TransmitScaleCount;
end;

procedure InitializePowerTracking(Device: PAcDevice);
var
  Index: Byte;
begin
  Index := SwingIndex(Device);
  if Index >= TransmitScaleCount then
    Device^.DefaultOfdmIndex := DefaultOfdmSwingIndex
  else
    Device^.DefaultOfdmIndex := Index;
  Device^.ThermalAverageState := 0;
  Device^.DeltaPowerIndex := 0;
  Device^.DeltaPowerIndexLast := 0;
  Device^.PowerTrackTriggered := False;
  Device^.PowerTrackInitTrigger := True;
  Device^.ThermalMeterCalibrated := Device^.Efuse.ThermalMeter;
end;

{ ewma_thermal_add, then ewma_thermal_read. }
function AddThermal(Device: PAcDevice; Thermal: Byte): Byte;
var
  State: LongWord;
begin
  State := Device^.ThermalAverageState;
  if State <> 0 then
    State := (((State shl ThermalWeightShift) - State) + (LongWord(Thermal) shl ThermalPrecision)) shr
      ThermalWeightShift
  else
    State := LongWord(Thermal) shl ThermalPrecision;
  Device^.ThermalAverageState := State;
  Result := State shr ThermalPrecision;
end;

function Difference(First, Second: Byte): Byte;
begin
  if First > Second then
    Result := First - Second
  else
    Result := Second - First;
end;

{ rtw_phy_config_swing_table for path A and rtw_phy_pwrtrack_get_pwridx:
  the positive table when warmer than the efuse's value, else the
  negative one. }
function DeltaPowerIndexOf(Device: PAcDevice; Delta: Byte): ShortInt;
var
  Channel: Byte;
  Positive: Boolean;
  Group: Integer;
begin
  Channel := Device^.CenterChannel;
  Positive := Device^.ThermalAverage > Device^.Efuse.ThermalMeter;
  { IS_CH_5G_BAND_1/2 (36-48, 52-64), _3 (100-144), _4 (149-177). }
  if ((Channel >= 36) and (Channel <= 48)) or ((Channel >= 52) and (Channel <= 64)) then
    Group := 0
  else if (Channel >= 100) and (Channel <= 144) then
    Group := 1
  else if (Channel >= 149) and (Channel <= 177) then
    Group := 2
  else
    Group := -1;
  if Group >= 0 then
  begin
    if Positive then
      Exit(PowerTrack5gAPositive[Group * PowerTrackTableSize + Delta])
    else
      Exit(-ShortInt(PowerTrack5gANegative[Group * PowerTrackTableSize + Delta]));
  end
  else if (Channel <= 14) and (Device^.TransmitRate <= DescRate11m) then
  begin
    if Positive then
      Exit(PowerTrack2gCckAPositive[Delta])
    else
      Exit(-ShortInt(PowerTrack2gCckANegative[Delta]));
  end;
  if Positive then
    Result := PowerTrack2gAPositive[Delta]
  else
    Result := -ShortInt(PowerTrack2gANegative[Delta]);
end;

{ rtw8821c_txagc_swing_offset. }
procedure SwingOffset(Device: PAcDevice; PowerOffset: Byte; PowerOffsetLower: ShortInt; out AgcIndex: ShortInt;
  out Swing: Byte);
var
  Delta: Integer;
  UpperBound: Integer;
begin
  Delta := Device^.DeltaPowerIndex;
  UpperBound := Device^.DefaultOfdmIndex + 10;
  AgcIndex := 0;
  Swing := Device^.DefaultOfdmIndex;
  if PowerOffset > $F then
    PowerOffset := $F;
  if PowerOffsetLower < -15 then
    PowerOffsetLower := -15;
  if Delta >= 0 then
  begin
    if Delta <= PowerOffset then
      AgcIndex := Delta
    else
    begin
      AgcIndex := PowerOffset;
      if Device^.DefaultOfdmIndex + Delta - PowerOffset < UpperBound then
        Swing := Device^.DefaultOfdmIndex + Delta - PowerOffset
      else
        Swing := UpperBound;
    end;
  end
  else if Delta >= PowerOffsetLower then
    AgcIndex := Delta
  else
  begin
    if Device^.DefaultOfdmIndex > PowerOffsetLower - Delta then
      Swing := Device^.DefaultOfdmIndex + Delta - PowerOffsetLower
    else
      Swing := 0;
    AgcIndex := PowerOffsetLower;
  end;
  if Swing >= TransmitScaleCount then
    Swing := TransmitScaleCount - 1;
end;

{ rtw8821c_pwrtrack_set and rtw8821c_pwrtrack_set_pwr. }
procedure SetTrackedPower(Device: PAcDevice);
var
  PowerIndex, Swing: Byte;
  AgcIndex: ShortInt;
begin
  PowerIndex := PathTransmitPowerIndex(Device, Device^.TransmitRate);
  if PowerIndex > MaximumPowerIndex then
    PowerIndex := MaximumPowerIndex;
  SwingOffset(Device, MaximumPowerIndex - PowerIndex, -ShortInt(PowerIndex), AgcIndex, Swing);
  WriteMask32(Device, RegTxagcidx, $7E, LongWord(LongInt(AgcIndex)));
  WriteMask32(Device, RegTxscaleA, $FFE00000, Rtl8821cTransmitScale[Swing]);
end;

{ rtw8821c_phy_pwrtrack. }
procedure TrackThermal(Device: PAcDevice);
var
  Thermal, Delta: Byte;
  Changed: Boolean;
begin
  if Device^.Efuse.ThermalMeter = $FF then
    Exit;
  Thermal := ReadRf(Device, RfPathA, RfTMeter, $FC00);
  Device^.ThermalAverage := AddThermal(Device, Thermal);
  Changed := True;
  if Device^.PowerTrackInitTrigger then
    Device^.PowerTrackInitTrigger := False
  else if Device^.ThermalAverage = Thermal then
    Changed := False;
  if Changed then
  begin
    Delta := Difference(Device^.ThermalAverage, Device^.Efuse.ThermalMeter);
    if Delta > PowerTrackTableSize - 1 then
      Delta := PowerTrackTableSize - 1;
    Device^.DeltaPowerIndex := DeltaPowerIndexOf(Device, Delta);
    if Device^.DeltaPowerIndex <> Device^.DeltaPowerIndexLast then
    begin
      Device^.DeltaPowerIndexLast := Device^.DeltaPowerIndex;
      SetTrackedPower(Device);
    end;
  end;
  { rtw_phy_pwrtrack_need_iqk. }
  if Difference(Device^.ThermalAverage, Device^.ThermalMeterCalibrated) >= IqkThreshold then
  begin
    Device^.ThermalMeterCalibrated := Device^.ThermalAverage;
    CalibratePhy(Device, Device^.Associated);
  end;
end;

procedure TrackPower(Device: PAcDevice);
begin
  if not Device^.PowerTrackTriggered then
  begin
    WriteRf(Device, RfPathA, RfTMeter, $30000, $03);
    Device^.PowerTrackTriggered := True;
    Exit;
  end;
  TrackThermal(Device);
  Device^.PowerTrackTriggered := False;
end;

end.
