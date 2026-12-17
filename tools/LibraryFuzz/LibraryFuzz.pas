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
  LibraryFuzz: the parsers of the userland libraries over damaged copies
  of their test corpora, with range, overflow and stack checks on
  (Fuzz.Runner says what counts as a finding).

    LibraryFuzz <target> <work-directory> [iterations] [seed] [corpus-directory...]
    LibraryFuzz --replay <target> <file>

  Each target takes the corpus files with its extensions (all files when
  it names none).
}
program LibraryFuzz;

{$mode objfpc}
{$H+}

uses
  {$ifdef unix}cthreads,{$endif} Fuzz.GuardedHeap, SysUtils, Classes, Fuzz.Runner, Fuzz.Image, Fuzz.Compression,
  Fuzz.Documents, Fuzz.Pdf, Fuzz.Fonts, Fuzz.Containers, Fuzz.Media, Fuzz.Protocols;

type
  TTargetEntry = record
    Name: string;
    Target: TFuzzTarget;
    Extensions: string;
  end;

const
  Targets: array[0..10] of TTargetEntry = (
    (Name: 'image'; Target: @FuzzImage; Extensions: ImageExtensions),
    (Name: 'compression'; Target: @FuzzCompression; Extensions: ''),
    (Name: 'json'; Target: @FuzzJson; Extensions: '.json'),
    (Name: 'xml'; Target: @FuzzXml; Extensions: '.xml,.xhtml,.svg,.dtd,.ent'),
    (Name: 'svg'; Target: @FuzzSvg; Extensions: '.svg'),
    (Name: 'pdf'; Target: @FuzzPdf; Extensions: '.pdf'),
    (Name: 'font'; Target: @FuzzFont; Extensions: '.ttf,.otf,.ttc,.otc'),
    (Name: 'archive'; Target: @FuzzArchive; Extensions: '.zip,.tar,.gz,.xz,.zst,.tgz'),
    (Name: 'wasm'; Target: @FuzzWasm; Extensions: '.wasm'),
    (Name: 'media'; Target: @FuzzMedia; Extensions: '.wav,.flac,.ogg,.oga,.opus,.mkv,.webm,.mp4,.m4a,.ivf,.obu,.mp3'),
    (Name: 'protocols'; Target: @FuzzProtocols; Extensions: '.seed')
  );

function FindTarget(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Targets) do
    if Targets[Index].Name = Name then
      Exit(Index);
  WriteLn('unknown target: ', Name);
  Halt(2);
end;

var
  Corpus: TStringList;
  Options: TFuzzOptions;
  Index, Chosen: LongInt;

begin
  if ParamCount < 2 then
  begin
    WriteLn('usage: LibraryFuzz <target> <work-directory> [iterations] [seed] [corpus-directory...]');
    WriteLn('       LibraryFuzz --replay <target> <file>');
    Halt(2);
  end;
  if ParamStr(1) = '--replay' then
  begin
    ReplayInput(Targets[FindTarget(ParamStr(2))].Target, ParamStr(3));
    Exit;
  end;
  Chosen := FindTarget(ParamStr(1));
  Options := FuzzOptionsFromCommandLine(2);
  Corpus := nil;
  for Index := 5 to ParamCount do
    AddCorpus(Corpus, ParamStr(Index), Targets[Chosen].Extensions, Options.MaximumFileSize);
  if RunFuzz(Targets[Chosen].Name, Targets[Chosen].Target, Corpus, Options) > 0 then
    ExitCode := 1;
  Corpus.Free;
end.
