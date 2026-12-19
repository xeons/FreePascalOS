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
  What the threads of one fsstress process share: the volume under
  test, the model, the run's settings and counters, and the flag that
  stops the workers.
}
unit FsStress.Context;

{$mode objfpc}{$H+}

interface

uses
  FsStress.Model,
  FsStress.Volumes,
  FsStress.Journal;

type
  TOperationKind = (OperationCreate, OperationWrite, OperationAppend, OperationOverwrite,
    OperationTruncate, OperationMappedWrite, OperationSync, OperationVerify, OperationRename,
    OperationHardLink, OperationUnlinkName, OperationSymbolicLink, OperationRemoveLink,
    OperationMakeFolder, OperationRemoveFolder, OperationDelete);

  TStressContext = class
  public
    Target: TStressTarget;
    Model: TStressModel;
    Seed: QWord;
    { Set to stop the workers. }
    Stopping: LongInt;
    { In crash runs: what fsync acknowledged goes here first. }
    SyncLog: TSyncLog;
    { The most files this process keeps, and the largest. }
    MaximumFiles: LongInt;
    MaximumFileBytes: QWord;
    { Shared writable mappings work on this volume. }
    MappedWritesWork: LongInt;
    { Counters (atomic). }
    Operations: array[TOperationKind] of LongInt;
    NoSpaceErrors: LongInt;
    constructor Create(constref StressTarget: TStressTarget; StressModel: TStressModel; RunSeed: QWord;
      ProcessCount: LongInt);
    function ShouldStop: Boolean;
    procedure Stop;
    procedure Count(Kind: TOperationKind);
    procedure CountNoSpace;
    function OperationSummary: string;
  end;

const
  OperationNames: array[TOperationKind] of string = ('create', 'write', 'append', 'overwrite',
    'truncate', 'mapped-write', 'fsync', 'verify', 'rename', 'hard-link', 'unlink-name', 'symlink',
    'remove-link', 'mkdir', 'rmdir', 'delete');

implementation

uses
  SysUtils,
  Math;

constructor TStressContext.Create(constref StressTarget: TStressTarget; StressModel: TStressModel;
  RunSeed: QWord; ProcessCount: LongInt);
begin
  inherited Create;
  Target := StressTarget;
  Model := StressModel;
  Seed := RunSeed;
  MaximumFiles := 120;
  { Room for every process's files several times over; the limits phase
    fills what is left. }
  MaximumFileBytes := Target.TotalBytes div QWord(MaximumFiles * 4 * Max(1, ProcessCount));
  MaximumFileBytes := Max(QWord(8192), Min(QWord(1024 * 1024), MaximumFileBytes));
  MappedWritesWork := 1;
end;

function TStressContext.ShouldStop: Boolean;
begin
  Result := InterlockedExchangeAdd(Stopping, 0) <> 0;
end;

procedure TStressContext.Stop;
begin
  InterlockedExchange(Stopping, 1);
end;

procedure TStressContext.Count(Kind: TOperationKind);
begin
  InterlockedIncrement(Operations[Kind]);
end;

procedure TStressContext.CountNoSpace;
begin
  InterlockedIncrement(NoSpaceErrors);
end;

function TStressContext.OperationSummary: string;
var
  Kind: TOperationKind;
  Total: LongInt;
begin
  Result := '';
  Total := 0;
  for Kind := Low(TOperationKind) to High(TOperationKind) do
  begin
    Inc(Total, Operations[Kind]);
    if Operations[Kind] > 0 then
      Result := Result + Format(' %s=%d', [OperationNames[Kind], Operations[Kind]]);
  end;
  Result := Format('%d operations (%s ), no space %d times', [Total, Result, NoSpaceErrors]);
end;

end.
