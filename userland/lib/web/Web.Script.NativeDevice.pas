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
  The natives of platform/32-device.js (Web.DeviceInfo) and
  platform/51-scheduling.js:

    deviceMemory()      navigator.deviceMemory's value (GiB, bucketed)
    keyboardLayout()    the system keyboard layout's name ("us")
    continuationData()  the realm's continuation-preserved data
    setContinuationData(value)
                        sets it (TJsRealm.ContinuationData: promise
                        jobs made while it is set run with it)
}
unit Web.Script.NativeDevice;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineDeviceNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Web.DeviceInfo;

function DeviceNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    case Callee.Magic of
      0: Result := JsNumber(DeviceMemoryGigabytes);
      1: Result := Context.TextValue(KeyboardLayoutName);
      2: Result := R.ContinuationData;
    else
      begin
        if ArgCount > 0 then
          R.ContinuationData := Args^[0]
        else
          R.ContinuationData := JsUndefined;
        Result := JsUndefined;
      end;
    end;
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineDeviceNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'deviceMemory', @DeviceNativeEntry, 0, 0);
  Context.Engine.DefineFunction(Natives, 'keyboardLayout', @DeviceNativeEntry, 0, 1);
  Context.Engine.DefineFunction(Natives, 'continuationData', @DeviceNativeEntry, 0, 2);
  Context.Engine.DefineFunction(Natives, 'setContinuationData', @DeviceNativeEntry, 1, 3);
end;

end.
