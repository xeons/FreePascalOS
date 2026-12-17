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
  Targets for containers: archives (zip and tar, plain or compressed;
  every entry extracted into a stream that keeps nothing) and WebAssembly
  modules (decoded and validated, then compiled).
}
unit Fuzz.Containers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzArchive(const Data: TBytes);
procedure FuzzWasm(const Data: TBytes);

implementation

uses
  Classes, Archive.Entries, Archive.Readers, Archive.ZipReader, Archive.TarReader, Wasm.Errors, Wasm.Types, Wasm.Module, Wasm.Runtime, Wasm.Api;

type
  { Counts what is written and keeps none of it; past the limit it
    stops the extraction (a bomb is refused, not a finding). }
  TDiscardStream = class(TStream)
  private
    FWritten: Int64;
  public
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

  EExtractionLimit = class(Exception);

const
  ExtractionLimit = 64 shl 20;

function TDiscardStream.Write(const Buffer; Count: LongInt): LongInt;
begin
  Inc(FWritten, Count);
  if FWritten > ExtractionLimit then
    raise EExtractionLimit.Create('extraction limit');
  Result := Count;
end;

function TDiscardStream.Read(var Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
end;

function TDiscardStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  Result := FWritten;
end;

procedure FuzzArchive(const Data: TBytes);
var
  Source: TBytesStream;
  Reader: TArchiveReader;
  Format: TArchiveFormat;
  Sink: TDiscardStream;
  Index: LongInt;
begin
  Source := TBytesStream.Create(Data);
  try
    Format := DetectArchiveFormat(Source);
    Source.Position := 0;
    case Format of
      ArchiveZip: Reader := TZipReader.Create(Source);
      ArchiveTar, ArchiveTarGzip, ArchiveTarZstd, ArchiveTarXz: Reader := TTarReader.Create(Source, Format);
    else
      Exit;
    end;
    Sink := TDiscardStream.Create;
    try
      for Index := 0 to Reader.Count - 1 do
      begin
        if Index >= 200 then
          Break;
        try
          Reader.ExtractToStream(Index, Sink);
        except
          on E: EArchiveError do ;
          on E: EExtractionLimit do
            Break;
        end;
      end;
    finally
      Sink.Free;
      Reader.Free;
    end;
  finally
    Source.Free;
  end;
end;

type
  { Ends a module's run after a bounded number of interrupt checks. }
  TWasmWatchdog = class
    Checks: LongInt;
    function Interrupt(Store: TWasmStore): Boolean;
  end;

function TWasmWatchdog.Interrupt(Store: TWasmStore): Boolean;
begin
  Inc(Checks);
  Result := Checks > 200;
end;

{ A module without imports instantiated (its start function run) and
  every exported function called with zero arguments. }
procedure RunModule(Module: TWasmModule);
var
  Options: TWasmStoreOptions;
  Store: TWasmStore;
  Watchdog: TWasmWatchdog;
  Instance: TWasmModuleInstance;
  Exported: TWasmNamedExternalArray;
  Arguments: TWasmValueArray;
  Index: LongInt;
begin
  if Length(WasmModuleImports(Module)) > 0 then
    Exit;
  Options := TWasmStore.DefaultOptions;
  Options.InterruptInterval := 1000;
  Options.MaximumMemoryBytes := 64 shl 20;
  Options.MaximumHeapBytes := 64 shl 20;
  Watchdog := TWasmWatchdog.Create;
  Store := TWasmStore.Create(Options);
  try
    Store.OnInterrupt := @Watchdog.Interrupt;
    try
      Instance := WasmInstantiate(Store, Module, nil);
      Exported := WasmInstanceExports(Instance);
      for Index := 0 to High(Exported) do
        if Exported[Index].External.Kind = ekFunction then
        begin
          Arguments := nil;
          SetLength(Arguments, Length(Exported[Index].External.Func.FunctionType.Params));
          try
            WasmCall(Exported[Index].External.Func, Arguments);
          except
            on E: EWasmError do ;
          end;
        end;
    except
      on E: EWasmError do ;
    end;
  finally
    Store.Free;
    Watchdog.Free;
  end;
end;

procedure FuzzWasm(const Data: TBytes);
var
  Module: TWasmModule;
begin
  try
    Module := WasmCompile(Data);
  except
    on E: EWasmError do
      Exit;
  end;
  try
    RunModule(Module);
  finally
    Module.Release;
  end;
end;

end.
