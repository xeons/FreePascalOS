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
  The stored Wi-Fi networks: /etc/wireless/networks, owned by root and
  readable by root only (mode 600; the folder 700), since it holds the
  passwords. One network a line, tab separated: the SSID in hexadecimal
  (any bytes may be in an SSID), the password in hexadecimal, the
  security (ProfileSecurity*), the priority (higher first) and the flags
  (autoconnect, hidden); for WPA2/WPA3-Enterprise then the EAP method,
  the inner method, the identity, the anonymous identity, the server's
  name, and the CA certificate, client certificate and private key
  themselves (PEM, hexadecimal). A line "country<TAB>XX" keeps the
  user's country. Written whole to a new file that replaces the old one.
}
unit WirelessService.Profiles;

{$mode objfpc}
{$H+}

interface

uses
  Sys.WirelessService;

const
  ProfilesFolder = '/etc/wireless';
  ProfilesPath = '/etc/wireless/networks';

type
  TWirelessProfile = record
    Ssid: string;
    Password: string;
    Security: LongWord;
    Priority: LongInt;
    Flags: LongWord;
    EapMethod: LongWord;
    EapPhase2: LongWord;
    Identity: string;
    AnonymousIdentity: string;
    ServerName: string;
    CaCertificate: string;
    ClientCertificate: string;
    PrivateKey: string;
  end;
  TWirelessProfileArray = array of TWirelessProfile;

var
  Profiles: TWirelessProfileArray;
  StoredCountry: string = '';

procedure LoadProfiles;
procedure SaveProfiles;
function FindProfile(const Ssid: string): Integer;
{ Adds or replaces (keeping the priority unless given). }
procedure StoreProfile(const Profile: TWirelessProfile);
function ForgetProfile(const Ssid: string): Boolean;

implementation

uses
  SysUtils,
  Classes,
  Sys.Files;

function ToHex(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    Result := Result + LowerCase(IntToHex(Ord(Text[Index]), 2));
end;

function FromHex(const Hex: string): string;
var
  Index: Integer;
begin
  Result := '';
  Index := 1;
  while Index < Length(Hex) do
  begin
    Result := Result + Chr(StrToIntDef('$' + Copy(Hex, Index, 2), 0));
    Inc(Index, 2);
  end;
end;

procedure LoadProfiles;
var
  Lines, Fields: TStringList;
  Index: Integer;
  Profile: TWirelessProfile;
begin
  SetLength(Profiles, 0);
  if not FileExists(ProfilesPath) then
    Exit;
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    try
      Lines.LoadFromFile(ProfilesPath);
    except
      Exit;
    end;
    Fields.Delimiter := #9;
    Fields.StrictDelimiter := True;
    for Index := 0 to Lines.Count - 1 do
    begin
      Fields.DelimitedText := Lines[Index];
      if (Fields.Count = 2) and (Fields[0] = 'country') then
      begin
        StoredCountry := Fields[1];
        Continue;
      end;
      if Fields.Count < 5 then
        Continue;
      Profile.Ssid := FromHex(Fields[0]);
      Profile.Password := FromHex(Fields[1]);
      Profile.Security := StrToIntDef(Fields[2], 0);
      Profile.Priority := StrToIntDef(Fields[3], 0);
      Profile.Flags := StrToIntDef(Fields[4], WirelessServiceAutoConnect);
      Profile.EapMethod := WirelessEapNone;
      Profile.EapPhase2 := 0;
      Profile.Identity := '';
      Profile.AnonymousIdentity := '';
      Profile.ServerName := '';
      Profile.CaCertificate := '';
      Profile.ClientCertificate := '';
      Profile.PrivateKey := '';
      if Fields.Count >= 13 then
      begin
        Profile.EapMethod := StrToIntDef(Fields[5], 0);
        Profile.EapPhase2 := StrToIntDef(Fields[6], 0);
        Profile.Identity := FromHex(Fields[7]);
        Profile.AnonymousIdentity := FromHex(Fields[8]);
        Profile.ServerName := FromHex(Fields[9]);
        Profile.CaCertificate := FromHex(Fields[10]);
        Profile.ClientCertificate := FromHex(Fields[11]);
        Profile.PrivateKey := FromHex(Fields[12]);
      end;
      if Profile.Ssid <> '' then
      begin
        SetLength(Profiles, Length(Profiles) + 1);
        Profiles[High(Profiles)] := Profile;
      end;
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

procedure SaveProfiles;
var
  Lines: TStringList;
  Index: Integer;
  Temporary: string;
begin
  CreateDirectory(ProfilesFolder);
  ChangeMode(ProfilesFolder, &700);
  Lines := TStringList.Create;
  try
    if StoredCountry <> '' then
      Lines.Add('country'#9 + StoredCountry);
    for Index := 0 to High(Profiles) do
      with Profiles[Index] do
        if EapMethod = WirelessEapNone then
          Lines.Add(ToHex(Ssid) + #9 + ToHex(Password) + #9 + IntToStr(Security) + #9 + IntToStr(Priority) + #9 +
            IntToStr(Flags))
        else
          Lines.Add(ToHex(Ssid) + #9 + ToHex(Password) + #9 + IntToStr(Security) + #9 + IntToStr(Priority) + #9 +
            IntToStr(Flags) + #9 + IntToStr(EapMethod) + #9 + IntToStr(EapPhase2) + #9 + ToHex(Identity) + #9 +
            ToHex(AnonymousIdentity) + #9 + ToHex(ServerName) + #9 + ToHex(CaCertificate) + #9 +
            ToHex(ClientCertificate) + #9 + ToHex(PrivateKey));
    Temporary := ProfilesPath + '.new';
    try
      Lines.SaveToFile(Temporary);
      ChangeMode(PChar(Temporary), &600);
      RenameFile(Temporary, ProfilesPath);
    except
      on Error: Exception do
        WriteLn('wireless: could not write ', ProfilesPath, ': ', Error.Message);
    end;
  finally
    Lines.Free;
  end;
end;

function FindProfile(const Ssid: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Profiles) do
    if Profiles[Index].Ssid = Ssid then
      Exit(Index);
  Result := -1;
end;

procedure StoreProfile(const Profile: TWirelessProfile);
var
  Index: Integer;
begin
  Index := FindProfile(Profile.Ssid);
  if Index < 0 then
  begin
    SetLength(Profiles, Length(Profiles) + 1);
    Index := High(Profiles);
  end;
  Profiles[Index] := Profile;
  SaveProfiles;
end;

function ForgetProfile(const Ssid: string): Boolean;
var
  Index, Position: Integer;
begin
  Index := FindProfile(Ssid);
  Result := Index >= 0;
  if not Result then
    Exit;
  for Position := Index to High(Profiles) - 1 do
    Profiles[Position] := Profiles[Position + 1];
  SetLength(Profiles, Length(Profiles) - 1);
  SaveProfiles;
end;

end.
