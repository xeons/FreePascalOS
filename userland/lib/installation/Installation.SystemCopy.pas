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
  Copying the running system onto the new system volume: every file,
  folder, symbolic link and FIFO on the system volume, with its owner,
  group, mode (set-user-ID bits too), and times to the nanosecond
  (Sys.FileCopies); files with several names stay one file with
  several names (hard links). Other volumes mounted inside it (/tmp,
  /dev, /volumes, anything in /etc/fstab) are not entered: their
  folders are made, empty, as mount points.

  Some folders are made empty rather than copied: what belongs to the
  running session or to the live medium (TransientFolders: /tmp, the
  logs, the homes, the package downloads, root's own settings), and
  whatever the live medium's /etc/installation/exclude lists, one path
  a line (# for comments): a folder listed is made empty, a file listed
  is left out. The installer image's /etc/live-image and
  /var/cache/installer are left out altogether.

  The sizes are counted first, so the progress is by bytes. Each
  problem is logged; the copy goes on and fails at the end if anything
  could not be copied.
}
unit Installation.SystemCopy;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Installation.Progress;

const
  ExclusionListPath = '/etc/installation/exclude';

type
  TSystemCopier = class
  private
    FSourceRoot: string;
    FTargetRoot: string;
    FReporter: TInstallationReporter;
    FExcluded: TStringList;
    FRootVolume: LongWord;
    FTotalBytes: QWord;
    FCopiedBytes: QWord;
    FFileCount: QWord;
    FFolderCount: QWord;
    FLinkCount: QWord;
    FProblemCount: Integer;
    FLastReported: Double;
    { Node numbers of files with several names, and the first copy's
      path. }
    FLinkedNodes: TStringList;
    procedure LoadExclusions;
    function IsExcluded(const RelativePath: string): Boolean;
    procedure CountTree(const RelativePath: string);
    procedure CopyTree(const RelativePath: string);
    procedure CopyItem(const RelativePath: string);
    procedure CopyFolder(const RelativePath: string);
    procedure CopyRegularFile(const RelativePath: string; LinkCount: LongWord; NodeNumber: QWord);
    procedure Problem(const Text: string; Error: LongInt);
    procedure ReportBytes;
  public
    { SourceRoot '' copies this system ("/"); TargetRoot is where the new
      system volume is mounted ("/volumes/disk2p2"). }
    constructor Create(const SourceRoot, TargetRoot: string; Reporter: TInstallationReporter);
    destructor Destroy; override;
    { Copies everything; False if anything could not be copied. }
    function Run: Boolean;
    { The bytes of the files to copy (counted by Run, or by CountBytes). }
    function CountBytes: QWord;
    property CopiedBytes: QWord read FCopiedBytes;
  end;

{ The folders made empty on the new system: relative to its root. }
function TransientFolderCount: Integer;
function TransientFolderAt(Index: Integer): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.FileCopies,
  Util.Directories,
  Installation.Sizes,
  Installation.LiveSystem;

const
  TransientFolders: array[0..6] of string = ('/tmp', '/home', '/var/log', '/var/cache/pkg', '/.settings',
    '/volumes', '/etc/installation');
  { The installer image's own (Installation.LiveSystem), not even made
    empty; Installation.LiveLeftovers puts back what they replaced. }
  LiveImagePaths: array[0..1] of string = (LiveImageMarker, InstallerCacheFolder);

function IsLiveImagePath(const RelativePath: string): Boolean;
var
  Path: string;
begin
  for Path in LiveImagePaths do
    if Path = RelativePath then
      Exit(True);
  Result := False;
end;

function TransientFolderCount: Integer;
begin
  Result := Length(TransientFolders);
end;

function TransientFolderAt(Index: Integer): string;
begin
  Result := TransientFolders[Index];
end;

function ProgressOfPiece(PieceBytes: QWord; Context: Pointer): Boolean;
var
  Copier: TSystemCopier;
begin
  Copier := TSystemCopier(Context);
  Inc(Copier.FCopiedBytes, PieceBytes);
  Copier.ReportBytes;
  Result := True;
end;

constructor TSystemCopier.Create(const SourceRoot, TargetRoot: string; Reporter: TInstallationReporter);
begin
  inherited Create;
  FSourceRoot := ExcludeTrailingPathDelimiter(SourceRoot);
  FTargetRoot := ExcludeTrailingPathDelimiter(TargetRoot);
  FReporter := Reporter;
  FExcluded := TStringList.Create;
  FExcluded.Sorted := True;
  FExcluded.Duplicates := dupIgnore;
  FLinkedNodes := TStringList.Create;
  FLinkedNodes.Sorted := True;
end;

destructor TSystemCopier.Destroy;
begin
  FExcluded.Free;
  FLinkedNodes.Free;
  inherited Destroy;
end;

procedure TSystemCopier.LoadExclusions;
var
  Lines: TStringList;
  Line: string;
  Index: Integer;
begin
  FExcluded.Clear;
  for Index := 0 to High(TransientFolders) do
    FExcluded.Add(TransientFolders[Index]);
  if not FileExists(FSourceRoot + ExclusionListPath) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(FSourceRoot + ExclusionListPath);
    except
      on Error: Exception do
        FReporter.Log('cannot read ' + ExclusionListPath + ': ' + Error.Message);
    end;
    for Line in Lines do
      if (Trim(Line) <> '') and (Trim(Line)[1] = '/') then
        FExcluded.Add(ExcludeTrailingPathDelimiter(Trim(Line)));
  finally
    Lines.Free;
  end;
  FReporter.LogFormat('%d paths left out (%s)', [FExcluded.Count, ExclusionListPath]);
end;

function TSystemCopier.IsExcluded(const RelativePath: string): Boolean;
var
  Index: Integer;
begin
  Result := FExcluded.Find(RelativePath, Index);
end;

procedure TSystemCopier.Problem(const Text: string; Error: LongInt);
begin
  Inc(FProblemCount);
  if Error <> ErrorNone then
    FReporter.Log('cannot copy ' + Text + ': ' + string(ErrorMessage(Error)))
  else
    FReporter.Log('cannot copy ' + Text);
end;

procedure TSystemCopier.ReportBytes;
var
  Fraction: Double;
begin
  if FTotalBytes = 0 then
    Exit;
  Fraction := FCopiedBytes / FTotalBytes;
  if Fraction - FLastReported >= 0.005 then
  begin
    FLastReported := Fraction;
    FReporter.StepProgress(Fraction);
  end;
end;

function ChildPath(const Folder, Name: string): string;
begin
  if Folder = '/' then
    Result := '/' + Name
  else
    Result := Folder + '/' + Name;
end;

procedure TSystemCopier.CountTree(const RelativePath: string);
var
  Information: TFileInformation;
  Names: TStringList;
  Name: string;
begin
  if IsLiveImagePath(RelativePath) or (GetLinkInformation(PChar(FSourceRoot + RelativePath), Information) <>
    ErrorNone) then
    Exit;
  if Information.Kind = KindFile then
    Inc(FTotalBytes, Information.SizeInBytes)
  else if (Information.Kind = KindDirectory) and (Information.VolumeNumber = FRootVolume) and
          ((RelativePath = '/') or not IsExcluded(RelativePath)) then
  begin
    Names := TStringList.Create;
    try
      if ListDirectory(FSourceRoot + RelativePath, Names) = ErrorNone then
        for Name in Names do
          if (Name <> '.') and (Name <> '..') then
            CountTree(ChildPath(RelativePath, Name));
    finally
      Names.Free;
    end;
  end;
end;

function TSystemCopier.CountBytes: QWord;
var
  Root: TFileInformation;
begin
  LoadExclusions;
  FTotalBytes := 0;
  if GetLinkInformation(PChar(FSourceRoot + '/'), Root) = ErrorNone then
  begin
    FRootVolume := Root.VolumeNumber;
    CountTree('/');
  end;
  Result := FTotalBytes;
end;

procedure TSystemCopier.CopyRegularFile(const RelativePath: string; LinkCount: LongWord; NodeNumber: QWord);
var
  Key: string;
  Index: Integer;
  Failure: TCopyFailure;
  Error: LongInt;
begin
  if LinkCount > 1 then
  begin
    Key := IntToHex(NodeNumber, 16);
    if FLinkedNodes.Find(Key, Index) then
    begin
      Error := CreateHardLink(PChar(FTargetRoot + FLinkedNodes.ValueFromIndex[Index]),
        PChar(FTargetRoot + RelativePath));
      if Error <> ErrorNone then
        Problem(RelativePath + ' (a second name)', Error)
      else
        Inc(FLinkCount);
      Exit;
    end;
  end;
  Failure := CopyFileData(PChar(FSourceRoot + RelativePath), PChar(FTargetRoot + RelativePath), CopyKeepAttributes,
    @ProgressOfPiece, Self);
  if Failure.Error <> ErrorNone then
  begin
    Problem(RelativePath, Failure.Error);
    Exit;
  end;
  Inc(FFileCount);
  if LinkCount > 1 then
    FLinkedNodes.Add(Key + '=' + RelativePath);
end;

procedure TSystemCopier.CopyFolder(const RelativePath: string);
var
  Information: TFileInformation;
  Error: LongInt;
begin
  if GetLinkInformation(PChar(FSourceRoot + RelativePath), Information) <> ErrorNone then
    Exit;
  if RelativePath <> '/' then
  begin
    Error := CreateDirectory(PChar(FTargetRoot + RelativePath));
    if (Error <> ErrorNone) and (Error <> ErrorExists) then
    begin
      Problem(RelativePath + '/', Error);
      Exit;
    end;
  end;
  Inc(FFolderCount);
  { Another volume's mount point, or a folder made empty. }
  if (Information.VolumeNumber = FRootVolume) and ((RelativePath = '/') or not IsExcluded(RelativePath)) then
    CopyTree(RelativePath);
  { After the contents, which change its times. }
  Error := CopyAttributes(PChar(FTargetRoot + RelativePath), Information, PChar(FSourceRoot + RelativePath));
  if Error <> ErrorNone then
    Problem(RelativePath + '/ (its owner, mode or times)', Error);
end;

procedure TSystemCopier.CopyItem(const RelativePath: string);
var
  Information: TFileInformation;
  Failure: TCopyFailure;
  Error: LongInt;
begin
  Error := GetLinkInformation(PChar(FSourceRoot + RelativePath), Information);
  if Error <> ErrorNone then
  begin
    Problem(RelativePath, Error);
    Exit;
  end;
  if IsLiveImagePath(RelativePath) or ((Information.Kind <> KindDirectory) and IsExcluded(RelativePath)) then
    Exit;
  case Information.Kind of
    KindDirectory:
      CopyFolder(RelativePath);
    KindFile:
      CopyRegularFile(RelativePath, Information.LinkCount, Information.NodeNumber);
    KindSymbolicLink:
      begin
        Failure := CopySymbolicLink(PChar(FSourceRoot + RelativePath), PChar(FTargetRoot + RelativePath),
          CopyKeepAttributes);
        if Failure.Error <> ErrorNone then
          Problem(RelativePath, Failure.Error)
        else
          Inc(FLinkCount);
      end;
    KindFifo:
      begin
        Error := CreateFifo(PChar(FTargetRoot + RelativePath));
        if Error = ErrorNone then
          Error := CopyAttributes(PChar(FTargetRoot + RelativePath), Information, PChar(FSourceRoot + RelativePath));
        if Error <> ErrorNone then
          Problem(RelativePath, Error);
      end;
  else
    { Devices and sockets belong to the running system. }
    FReporter.Log('left out ' + RelativePath + ' (a device or socket)');
  end;
end;

procedure TSystemCopier.CopyTree(const RelativePath: string);
var
  Names: TStringList;
  Name: string;
  Error: LongInt;
begin
  Names := TStringList.Create;
  try
    Error := ListDirectory(FSourceRoot + RelativePath, Names);
    if Error <> ErrorNone then
    begin
      Problem(RelativePath + '/ (its list of files)', Error);
      Exit;
    end;
    Names.Sort;
    for Name in Names do
      if (Name <> '.') and (Name <> '..') then
        CopyItem(ChildPath(RelativePath, Name));
  finally
    Names.Free;
  end;
end;

function TSystemCopier.Run: Boolean;
var
  SourceName: string;
begin
  CountBytes;
  SourceName := FSourceRoot;
  if SourceName = '' then
    SourceName := '/';
  FReporter.LogFormat('copying %s from %s to %s', [SizeToText(FTotalBytes), SourceName, FTargetRoot]);
  FCopiedBytes := 0;
  FProblemCount := 0;
  FLastReported := 0;
  FLinkedNodes.Clear;
  CopyFolder('/');
  FReporter.StepProgress(1);
  FReporter.LogFormat('copied %d files (%s), %d folders, %d links', [FFileCount, SizeToText(FCopiedBytes),
    FFolderCount, FLinkCount]);
  if FProblemCount > 0 then
    FReporter.Fail(IntToStr(FProblemCount) + ' items could not be copied');
  Result := FProblemCount = 0;
end;

end.
