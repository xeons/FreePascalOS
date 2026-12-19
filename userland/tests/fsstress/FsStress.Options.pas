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
  fsstress's command line:

    fsstress run LABEL[,LABEL...] [options]   stress, check, remount, check
    fsstress verify LABEL[,LABEL...] [options] check what a run left (after a reboot)
    fsstress worker LABEL --index N ...       one of a run's child processes

  LABEL is a volume's label, or "tmpfs" for a memory volume fsstress
  mounts. Options:

    --seconds N     how long the workers run (60)
    --seed N        the seed (the time); printed, to replay a run
    --threads N     worker threads of the main process (4)
    --processes N   child processes, each with half as many threads (2)
    --results DIR   where snapshots and the sync log go (another volume)
    --serial        several labels one after another, not at once
    --no-limits     leave the limits out
    --crash         a crash run: fsync often and log what it acknowledged;
                    with verify, check that log
}
unit FsStress.Options;

{$mode objfpc}{$H+}

interface

uses
  Classes;

type
  TCommand = (CommandRun, CommandVerify, CommandWorker, CommandHelp);

  TRunOptions = record
    Command: TCommand;
    Labels: TStringList;
    Seconds: QWord;
    Seed: QWord;
    Threads: LongInt;
    Processes: LongInt;
    ResultsFolder: string;
    Serial: Boolean;
    WithLimits: Boolean;
    CrashRun: Boolean;
    { worker: its number and where the memory volume is mounted. }
    WorkerIndex: LongInt;
    MemoryPath: string;
  end;

{ Reads the command line; False (with a message) if it is wrong. }
function ParseOptions(out Options: TRunOptions): Boolean;
procedure PrintUsage;
{ The arguments that pass Options on to a child (after the command and
  label). }
procedure AppendCommonArguments(const Options: TRunOptions; Arguments: TStringList);

implementation

uses
  SysUtils,
  Sys.Time;

procedure PrintUsage;
begin
  WriteLn('usage: fsstress run|verify LABEL[,LABEL...] [--seconds N] [--seed N] [--threads N]');
  WriteLn('         [--processes N] [--results DIR] [--serial] [--no-limits] [--crash]');
  WriteLn('LABEL: a volume label, or tmpfs for a memory volume.');
end;

function ParseOptions(out Options: TRunOptions): Boolean;
var
  Index: LongInt;
  Argument: string;

  function NextValue: string;
  begin
    Inc(Index);
    if Index > ParamCount then
      raise EConvertError.Create(Argument + ' needs a value');
    Result := ParamStr(Index);
  end;

begin
  Options := Default(TRunOptions);
  Options.Labels := TStringList.Create;
  Options.Seconds := 60;
  Options.Seed := QWord(WallClockNanoseconds) xor UptimeMilliseconds;
  Options.Threads := 4;
  Options.Processes := 2;
  Options.WithLimits := True;
  Result := False;
  if ParamCount < 2 then
  begin
    Options.Command := CommandHelp;
    Exit(ParamCount = 0);
  end;
  if ParamStr(1) = 'run' then
    Options.Command := CommandRun
  else if ParamStr(1) = 'verify' then
    Options.Command := CommandVerify
  else if ParamStr(1) = 'worker' then
    Options.Command := CommandWorker
  else
  begin
    WriteLn('fsstress: unknown command ', ParamStr(1));
    Exit;
  end;
  Options.Labels.Delimiter := ',';
  Options.Labels.StrictDelimiter := True;
  Options.Labels.DelimitedText := ParamStr(2);
  Index := 2;
  try
    while Index < ParamCount do
    begin
      Inc(Index);
      Argument := ParamStr(Index);
      if Argument = '--seconds' then
        Options.Seconds := StrToQWord(NextValue)
      else if Argument = '--seed' then
        Options.Seed := StrToQWord(NextValue)
      else if Argument = '--threads' then
        Options.Threads := StrToInt(NextValue)
      else if Argument = '--processes' then
        Options.Processes := StrToInt(NextValue)
      else if Argument = '--results' then
        Options.ResultsFolder := NextValue
      else if Argument = '--index' then
        Options.WorkerIndex := StrToInt(NextValue)
      else if Argument = '--memory' then
        Options.MemoryPath := NextValue
      else if Argument = '--serial' then
        Options.Serial := True
      else if Argument = '--no-limits' then
        Options.WithLimits := False
      else if Argument = '--crash' then
        Options.CrashRun := True
      else
      begin
        WriteLn('fsstress: unknown option ', Argument);
        Exit;
      end;
    end;
  except
    on Error: EConvertError do
    begin
      WriteLn('fsstress: ', Error.Message);
      Exit;
    end;
  end;
  if Options.Threads < 1 then
    Options.Threads := 1;
  Result := Options.Labels.Count > 0;
end;

procedure AppendCommonArguments(const Options: TRunOptions; Arguments: TStringList);
begin
  Arguments.Add('--seconds');
  Arguments.Add(IntToStr(Options.Seconds));
  Arguments.Add('--seed');
  Arguments.Add(IntToStr(Options.Seed));
  Arguments.Add('--threads');
  Arguments.Add(IntToStr(Options.Threads));
  Arguments.Add('--processes');
  Arguments.Add(IntToStr(Options.Processes));
  if Options.ResultsFolder <> '' then
  begin
    Arguments.Add('--results');
    Arguments.Add(Options.ResultsFolder);
  end;
  if not Options.WithLimits then
    Arguments.Add('--no-limits');
  if Options.CrashRun then
    Arguments.Add('--crash');
end;

end.
