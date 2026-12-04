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
  What the log service remembers in the system's settings
  (libconfiguration, /etc/settings/Logging.settings, written only when
  something is changed):

    [Channels.NAME]       MaximumBytes, RetentionDays (0: as long as
                          there is room)
    [Sources.NAME]        Channel, Owner (a user's number), Debug
                          (true: its debug records are kept)
    Debug = true          debug records of every source are kept

  The system's own sources are known without the file: the kernel, the
  service manager and every service of /etc/services (System), login,
  su and sshd (Security), pkg (Setup), the log service itself and the
  session manager (System), all root's. A source registered later
  belongs to the user who registered it; its channel may be one of its
  own, which the service then keeps too.
}
unit LogService.Settings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.Settings;

type
  TChannelLimits = record
    MaximumBytes: Int64;
    RetentionDays: LongWord;
  end;

  TSourceRegistration = record
    Name: string;
    Channel: string;
    OwnerId: LongWord;
    Debug: Boolean;
    { Known without the settings (the system's own). }
    BuiltIn: Boolean;
  end;
  TSourceRegistrations = array of TSourceRegistration;

  TLogServiceSettings = class
  private
    FGroup: string;
    FStore: TSettings;
    FBuiltIn: TSourceRegistrations;
    procedure AddBuiltIn(const Name, Channel: string);
    procedure AddServiceSources;
    function BuiltInIndex(const Name: string): LongInt;
  public
    { The settings group Group ("Logging"; a test's own). }
    constructor Create(const Group: string);
    destructor Destroy; override;
    function DefaultLimits(const Channel: string): TChannelLimits;
    function ChannelLimits(const Channel: string): TChannelLimits;
    function SetChannelLimits(const Channel: string; const Limits: TChannelLimits): LongInt;
    function FindSource(const Name: string; out Source: TSourceRegistration): Boolean;
    function RegisterSource(const Name, Channel: string; OwnerId: LongWord): LongInt;
    function SetSourceDebug(const Name: string; Enabled: Boolean): LongInt;
    function SourceDebug(const Name: string): Boolean;
    function AllSources: TSourceRegistrations;
    { Channels the registered sources name that are not the system's. }
    function CustomChannels: TStringArray;
    { The file changed (by hand, or another process): read it again. }
    procedure Refresh;
  end;

const
  DefaultSettingsGroup = 'Logging';
  BuiltInChannels: array[0..3] of string = ('System', 'Security', 'Application', 'Setup');
  RootId = 0;

function IsBuiltInChannel(const Channel: string): Boolean;
{ The spelling of a built-in channel ("system" is "System"), or Channel. }
function CanonicalChannel(const Channel: string): string;

implementation

uses
  Abi.SystemCalls,
  Sys.LogRecords,
  Configuration.Locations;

const
  ServiceDefinitionFolder = '/etc/services';
  MebiByte = 1024 * 1024;

function IsBuiltInChannel(const Channel: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(BuiltInChannels) do
    if SameText(BuiltInChannels[Index], Channel) then
      Exit(True);
  Result := False;
end;

function CanonicalChannel(const Channel: string): string;
var
  Index: LongInt;
begin
  for Index := 0 to High(BuiltInChannels) do
    if SameText(BuiltInChannels[Index], Channel) then
      Exit(BuiltInChannels[Index]);
  Result := Channel;
end;

constructor TLogServiceSettings.Create(const Group: string);
begin
  inherited Create;
  FGroup := Group;
  FStore := OpenSystemSettings;
  AddBuiltIn('kernel', ChannelSystem);
  AddBuiltIn('servicemanager', ChannelSystem);
  AddBuiltIn('log', ChannelSystem);
  AddBuiltIn('session', ChannelSystem);
  AddBuiltIn('systemsettings', ChannelSystem);
  AddBuiltIn('login', ChannelSecurity);
  AddBuiltIn('su', ChannelSecurity);
  AddBuiltIn('sshd', ChannelSecurity);
  AddBuiltIn('pkg', ChannelSetup);
  AddServiceSources;
end;

destructor TLogServiceSettings.Destroy;
begin
  FStore.Free;
  inherited Destroy;
end;

procedure TLogServiceSettings.AddBuiltIn(const Name, Channel: string);
var
  Index: LongInt;
begin
  if BuiltInIndex(Name) >= 0 then
    Exit;
  Index := Length(FBuiltIn);
  SetLength(FBuiltIn, Index + 1);
  FBuiltIn[Index].Name := Name;
  FBuiltIn[Index].Channel := Channel;
  FBuiltIn[Index].OwnerId := RootId;
  FBuiltIn[Index].Debug := False;
  FBuiltIn[Index].BuiltIn := True;
end;

{ Every service's name is a source of the System channel: its output
  comes from the service manager under that name. }
procedure TLogServiceSettings.AddServiceSources;
var
  Search: TSearchRec;
  Name: string;
begin
  if FindFirst(ServiceDefinitionFolder + '/*.service', faAnyFile, Search) <> 0 then
    Exit;
  repeat
    Name := ChangeFileExt(Search.Name, '');
    if IsValidLogName(Name) then
      AddBuiltIn(Name, ChannelSystem);
  until FindNext(Search) <> 0;
  FindClose(Search);
end;

function TLogServiceSettings.BuiltInIndex(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FBuiltIn) do
    if SameText(FBuiltIn[Index].Name, Name) then
      Exit(Index);
  Result := -1;
end;

function TLogServiceSettings.DefaultLimits(const Channel: string): TChannelLimits;
begin
  Result.RetentionDays := 30;
  if SameText(Channel, ChannelSecurity) then
  begin
    Result.MaximumBytes := 8 * MebiByte;
    Result.RetentionDays := 90;
  end
  else if SameText(Channel, ChannelSetup) then
  begin
    Result.MaximumBytes := 4 * MebiByte;
    Result.RetentionDays := 365;
  end
  else if IsBuiltInChannel(Channel) then
    Result.MaximumBytes := 16 * MebiByte
  else
    Result.MaximumBytes := 4 * MebiByte;
end;

function TLogServiceSettings.ChannelLimits(const Channel: string): TChannelLimits;
var
  Defaults: TChannelLimits;
  Section: string;
begin
  Defaults := DefaultLimits(Channel);
  Section := FGroup + '/Channels/' + Channel + '/';
  Result.MaximumBytes := FStore.ReadIntegerWithin(Section + 'MaximumBytes', Defaults.MaximumBytes, 256 * 1024,
    Int64(4096) * MebiByte);
  Result.RetentionDays := FStore.ReadIntegerWithin(Section + 'RetentionDays', Defaults.RetentionDays, 0, 36500);
end;

function TLogServiceSettings.SetChannelLimits(const Channel: string; const Limits: TChannelLimits): LongInt;
var
  Section: string;
begin
  Section := FGroup + '/Channels/' + Channel + '/';
  FStore.WriteInteger(Section + 'MaximumBytes', Limits.MaximumBytes, ScopeSystem);
  FStore.WriteInteger(Section + 'RetentionDays', Limits.RetentionDays, ScopeSystem);
  Result := FStore.Flush;
end;

function TLogServiceSettings.FindSource(const Name: string; out Source: TSourceRegistration): Boolean;
var
  Index: LongInt;
  Section: string;
  Channel: string;
begin
  Index := BuiltInIndex(Name);
  if Index >= 0 then
  begin
    Source := FBuiltIn[Index];
    Source.Debug := SourceDebug(Name);
    Exit(True);
  end;
  Source := Default(TSourceRegistration);
  if not IsValidLogName(Name) then
    Exit(False);
  Section := FGroup + '/Sources/' + Name + '/';
  Channel := FStore.ReadString(Section + 'Channel', '');
  if Channel = '' then
    Exit(False);
  Source.Name := Name;
  Source.Channel := CanonicalChannel(Channel);
  Source.OwnerId := FStore.ReadIntegerWithin(Section + 'Owner', RootId, 0, High(LongWord));
  Source.Debug := SourceDebug(Name);
  Result := True;
end;

function TLogServiceSettings.SourceDebug(const Name: string): Boolean;
begin
  Result := FStore.ReadBoolean(FGroup + '/Debug', False) or
    (IsValidLogName(Name) and FStore.ReadBoolean(FGroup + '/Sources/' + Name + '/Debug', False));
end;

function TLogServiceSettings.RegisterSource(const Name, Channel: string; OwnerId: LongWord): LongInt;
var
  Section: string;
begin
  Section := FGroup + '/Sources/' + Name + '/';
  FStore.WriteString(Section + 'Channel', CanonicalChannel(Channel), ScopeSystem);
  FStore.WriteInteger(Section + 'Owner', OwnerId, ScopeSystem);
  Result := FStore.Flush;
end;

function TLogServiceSettings.SetSourceDebug(const Name: string; Enabled: Boolean): LongInt;
begin
  FStore.WriteBoolean(FGroup + '/Sources/' + Name + '/Debug', Enabled, ScopeSystem);
  Result := FStore.Flush;
end;

function TLogServiceSettings.AllSources: TSourceRegistrations;
var
  Names: TStringArray;
  Index: LongInt;
  Source: TSourceRegistration;
begin
  Result := Copy(FBuiltIn);
  for Index := 0 to High(Result) do
    Result[Index].Debug := SourceDebug(Result[Index].Name);
  Names := FStore.ListSections(FGroup + '/Sources');
  for Index := 0 to High(Names) do
    if (BuiltInIndex(Names[Index]) < 0) and FindSource(Names[Index], Source) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Source;
    end;
end;

function TLogServiceSettings.CustomChannels: TStringArray;
var
  Sources: TSourceRegistrations;
  Index: LongInt;
  Known: LongInt;
  Seen: Boolean;
begin
  Result := nil;
  Sources := AllSources;
  for Index := 0 to High(Sources) do
  begin
    if IsBuiltInChannel(Sources[Index].Channel) or not IsValidLogName(Sources[Index].Channel) then
      Continue;
    Seen := False;
    for Known := 0 to High(Result) do
      if SameText(Result[Known], Sources[Index].Channel) then
        Seen := True;
    if not Seen then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Sources[Index].Channel;
    end;
  end;
end;

procedure TLogServiceSettings.Refresh;
begin
  FStore.CheckForChanges;
end;

end.
