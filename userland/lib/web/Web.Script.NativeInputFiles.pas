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
  The natives of platform/73-input-files.js (a file input's FileList):

    natives.inputFiles(input)          [[name, type, lastModified, bytes]]
                                       of the files chosen
    natives.inputFilesVersion(input)   a count of the choice's changes
    natives.setInputFiles(input, list) script's assignment of a FileList
                                       (entries as inputFiles gives them)
    natives.dataTransferFiles(data)    a DataTransfer's files (a drop's)

  The files are the input's form control state (Web.Dom.FormControls),
  which the web view sets from its file chooser or a drop.
}
unit Web.Script.NativeInputFiles;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineInputFileNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Web.Dom,
  Web.Dom.FormControls,
  Web.Dom.DataTransfer,
  Web.Bindings.Types;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function InputArg(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TElement;
var
  Native: TObject;
begin
  Native := Context.Unwrap(Arg(Args, Count, 0), InterfaceElement);
  if Native is TElement then
    Result := TElement(Native)
  else
    Result := nil;
end;

{ [[name, type, lastModified, bytes]] of Files. }
function FileEntries(Context: TBindingContext; const Files: TSelectedFiles): TJsValue;
var
  Items: array of TJsValue;
  Index: Integer;
  Contents: TJsValue;
begin
  Items := nil;
  begin
    SetLength(Items, Length(Files));
    for Index := 0 to High(Files) do
    begin
      if Length(Files[Index].Contents) > 0 then
        Contents := Context.Engine.NewUint8Array(@Files[Index].Contents[0], Length(Files[Index].Contents))
      else
        Contents := Context.Engine.NewUint8Array(nil, 0);
      Items[Index] := Context.NewArray([Context.TextValue(Files[Index].Name),
        Context.TextValue(Files[Index].MediaType), JsNumber(Files[Index].LastModified), Contents]);
    end;
  end;
  Result := Context.NewArray(Items);
end;

function NativeInputFiles(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Input: TElement;
begin
  Input := InputArg(Context, Args, ArgCount);
  if Input = nil then
    Result := FileEntries(Context, nil)
  else
    Result := FileEntries(Context, InputFiles(Input));
end;

{ The files of a DataTransfer (a drop's), as inputFiles gives them. }
function NativeDataTransferFiles(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Native: TObject;
begin
  Native := Context.Unwrap(Arg(Args, ArgCount, 0), InterfaceDataTransfer);
  if Native is TDataTransfer then
    Result := FileEntries(Context, TDataTransfer(Native).Files)
  else
    Result := FileEntries(Context, nil);
end;

function NativeInputFilesVersion(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Input: TElement;
begin
  Input := InputArg(Context, Args, ArgCount);
  if Input = nil then
    Result := JsNumber(0)
  else
    Result := JsNumber(InputFilesVersion(Input));
end;

function NativeSetInputFiles(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Input: TElement;
  List, Entry: TJsValue;
  Files: TSelectedFiles;
  Count, Index: Integer;
  Data: PByte;
  Size: SizeInt;
begin
  Result := JsUndefined;
  Input := InputArg(Context, Args, ArgCount);
  if Input = nil then
    Exit;
  List := Arg(Args, ArgCount, 1);
  Count := Trunc(Context.Engine.ToNumber(Context.Engine.GetProperty(List, 'length')));
  Files := nil;
  SetLength(Files, Count);
  for Index := 0 to Count - 1 do
  begin
    Entry := Context.Engine.GetProperty(List, IntToStr(Index));
    Files[Index].Name := Context.Engine.ToText(Context.Engine.GetProperty(Entry, '0'));
    Files[Index].MediaType := Context.Engine.ToText(Context.Engine.GetProperty(Entry, '1'));
    Files[Index].LastModified := Trunc(Context.Engine.ToNumber(Context.Engine.GetProperty(Entry, '2')));
    Files[Index].Contents := nil;
    if Context.Engine.BufferSourceData(Context.Engine.GetProperty(Entry, '3'), Data, Size) and (Size > 0) then
    begin
      SetLength(Files[Index].Contents, Size);
      Move(Data^, Files[Index].Contents[0], Size);
    end;
  end;
  SetInputFiles(Input, Files);
end;

type
  TInputFileNative = function(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;

const
  InputFileNativeCount = 4;
  InputFileNativeNames: array[0..InputFileNativeCount - 1] of string = ('inputFiles', 'inputFilesVersion',
    'setInputFiles', 'dataTransferFiles');
  InputFileNativeLengths: array[0..InputFileNativeCount - 1] of Integer = (1, 1, 2, 1);
  InputFileNativeRoutines: array[0..InputFileNativeCount - 1] of TInputFileNative = (@NativeInputFiles,
    @NativeInputFilesVersion, @NativeSetInputFiles, @NativeDataTransferFiles);

function InputFileNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    Result := InputFileNativeRoutines[Callee.Magic](Context, Args, ArgCount);
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineInputFileNatives(Context: TBindingContext; Natives: TJsObject);
var
  Index: Integer;
begin
  for Index := 0 to InputFileNativeCount - 1 do
    Context.Engine.DefineFunction(Natives, InputFileNativeNames[Index], @InputFileNativeEntry,
      InputFileNativeLengths[Index], Index);
end;

end.
