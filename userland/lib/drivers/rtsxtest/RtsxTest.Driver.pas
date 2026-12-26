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
  The rtsx-pci driver (RtsxPci.Driver: the PCR, the SD host, the MMC
  core, the card as a disk of the block class) whole, on a modelled
  RTS525A (RtsxReaderModel) with a modelled 16 MiB SD card in its slot
  instead of the function it is bound to, which there is no QEMU
  device for: the block class end to end in QEMU (make
  rtsx-pci-qemu-test). The function granted (QEMU's pci-testdev) is
  not touched. The card's blocks start as the model's pattern (byte i
  of the card: i * 7 + i div 512, modulo 256).

  The model's interrupt is no kernel object: the driver takes it in
  its own waits (the PCR's command and DMA waits look at it), so the
  host is given none to wait on; the card is in from the start, so no
  card detect interrupt is needed.
}
unit RtsxTest.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.Bus,
  RtsxReaderModel,
  RtsxPci.Driver;

type
  TRtsxModelDriver = class(TRtsxPciDriver)
  private
    FModel: TRtsxReaderModel;
    { The model's delays are not slept: the chip has nothing to wait
      for. }
    procedure SkipDelay(Microseconds: LongWord);
  public
    destructor Destroy; override;
    function Name: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function InterruptCount: LongInt; override;
  end;

implementation

const
  ModelDeviceId = $525A;
  { 16 MiB. }
  ModelCardBlocks = 32768;

destructor TRtsxModelDriver.Destroy;
begin
  inherited Destroy;
  { After the PCR, which used it; it frees its card. }
  FModel.Free;
end;

function TRtsxModelDriver.Name: string;
begin
  Result := 'rtsxtest';
end;

procedure TRtsxModelDriver.SkipDelay(Microseconds: LongWord);
begin
end;

function TRtsxModelDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  FModel := TRtsxReaderModel.Create(ModelDeviceId, False);
  FModel.Card := TModelSdCard.Create(FModel, ModelCardBlocks);
  FModel.SetPresence(ModelSdExist, 0);
  DelayHook := @SkipDelay;
  Result := inherited AddDevice(FModel, Identifier, Generation, RestartRecord);
end;

function TRtsxModelDriver.InterruptCount: LongInt;
begin
  Result := 0;
end;

end.
