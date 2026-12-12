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
  The natives of platform/33-clipboard.js, over the script environment's
  clipboard (TScriptEnvironment.ReadClipboard, WriteClipboard):

    clipboardRead()        the system clipboard's text, or null without one
    clipboardWrite(text)   true when the text went to the clipboard
}
unit Web.Script.NativeClipboard;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineClipboardNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions;

function ClipboardNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Text: string;
begin
  Context := ContextOfRealm(R);
  try
    if Callee.Magic = 0 then
    begin
      if Context.Environment.ReadClipboard(Context, Text) then
        Result := Context.TextValue(Text)
      else
        Result := JsNull;
    end
    else
    begin
      if ArgCount > 0 then
        Text := ValueToText(R, Args^[0])
      else
        Text := '';
      Result := JsBoolean(Context.Environment.WriteClipboard(Context, Text));
    end;
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineClipboardNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'clipboardRead', @ClipboardNativeEntry, 0, 0);
  Context.Engine.DefineFunction(Natives, 'clipboardWrite', @ClipboardNativeEntry, 1, 1);
end;

end.
