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
  MS-CHAPv2 (RFC 2759) as PEAP and TTLS carry it inside their tunnels:
  the NT password hash, the 24-byte NT response to the authenticator's
  challenge, and the authenticator's "S=" response the peer checks, for
  both sides; and the EAP-MSCHAPv2 packets (draft-kamath-pppext-eap-
  mschapv2: Challenge, Response, Success, Failure). Written from the
  RFC; checked against its section 9.2 example.
}
unit Wpa.MsChapV2;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

const
  MsChapChallenge = 1;
  MsChapResponse = 2;
  MsChapSuccess = 3;
  MsChapFailure = 4;

type
  TMsChapChallenge = array[0..15] of Byte;
  TNtResponse = array[0..23] of Byte;
  TPasswordHash = array[0..15] of Byte;

procedure NtPasswordHash(const Password: string; out Hash: TPasswordHash);
procedure ChallengeHash(const PeerChallenge, AuthenticatorChallenge: TMsChapChallenge; const UserName: string;
  Output: PByte);
procedure GenerateNtResponse(const AuthenticatorChallenge, PeerChallenge: TMsChapChallenge; const UserName,
  Password: string; out Response: TNtResponse);
{ "S=" and 40 upper-case hexadecimal digits. }
function GenerateAuthenticatorResponse(const Password: string; const NtResponse: TNtResponse;
  const PeerChallenge, AuthenticatorChallenge: TMsChapChallenge; const UserName: string): string;

{ EAP-MSCHAPv2 type data (after the EAP type byte). }
function BuildMsChapChallenge(Identifier: Byte; const Challenge: TMsChapChallenge; const ServerName: string): TBytes;
function BuildMsChapResponse(Identifier: Byte; const PeerChallenge: TMsChapChallenge; const Response: TNtResponse;
  const UserName: string): TBytes;
{ The authenticator's success (Message "S=... M=..."), or the peer's
  one-byte acknowledgement (Message empty). }
function BuildMsChapSuccess(Identifier: Byte; const Message: string): TBytes;
function BuildMsChapFailure(Identifier: Byte; const Message: string): TBytes;

implementation

uses
  Crypto.Digests,
  Crypto.Md4,
  Crypto.Des;

const
  Magic1 = 'Magic server to client signing constant';
  Magic2 = 'Pad to make it do more than one iteration';

function Utf16LittleEndian(const Text: string): TBytes;
var
  Wide: UnicodeString;
  Index: Integer;
begin
  Wide := UTF8Decode(Text);
  Result := nil;
  SetLength(Result, 2 * Length(Wide));
  for Index := 1 to Length(Wide) do
  begin
    Result[2 * (Index - 1)] := Ord(Wide[Index]) and $FF;
    Result[2 * (Index - 1) + 1] := Ord(Wide[Index]) shr 8;
  end;
end;

procedure NtPasswordHash(const Password: string; out Hash: TPasswordHash);
var
  Bytes: TBytes;
  Digest: TMd4Digest;
begin
  Bytes := Utf16LittleEndian(Password);
  if Length(Bytes) > 0 then
    ComputeMd4(@Bytes[0], Length(Bytes), Digest)
  else
    ComputeMd4(nil, 0, Digest);
  Move(Digest[0], Hash[0], 16);
  if Length(Bytes) > 0 then
    FillChar(Bytes[0], Length(Bytes), 0);
end;

procedure ChallengeHash(const PeerChallenge, AuthenticatorChallenge: TMsChapChallenge; const UserName: string;
  Output: PByte);
var
  Context: TDigestContext;
  Digest: TDigestOutput;
begin
  BeginDigest(Context, DigestSha1);
  UpdateDigest(Context, @PeerChallenge[0], 16);
  UpdateDigest(Context, @AuthenticatorChallenge[0], 16);
  if UserName <> '' then
    UpdateDigest(Context, @UserName[1], Length(UserName));
  FinishDigest(Context, Digest);
  Move(Digest[0], Output^, 8);
end;

procedure ChallengeResponse(Challenge: PByte; const Hash: TPasswordHash; out Response: TNtResponse);
var
  Key: array[0..20] of Byte;
begin
  FillChar(Key, SizeOf(Key), 0);
  Move(Hash[0], Key[0], 16);
  DesEncryptWith7ByteKey(@Key[0], Challenge, @Response[0]);
  DesEncryptWith7ByteKey(@Key[7], Challenge, @Response[8]);
  DesEncryptWith7ByteKey(@Key[14], Challenge, @Response[16]);
  FillChar(Key, SizeOf(Key), 0);
end;

procedure GenerateNtResponse(const AuthenticatorChallenge, PeerChallenge: TMsChapChallenge; const UserName,
  Password: string; out Response: TNtResponse);
var
  Challenge: array[0..7] of Byte;
  Hash: TPasswordHash;
begin
  ChallengeHash(PeerChallenge, AuthenticatorChallenge, UserName, @Challenge[0]);
  NtPasswordHash(Password, Hash);
  ChallengeResponse(@Challenge[0], Hash, Response);
  FillChar(Hash, SizeOf(Hash), 0);
end;

function GenerateAuthenticatorResponse(const Password: string; const NtResponse: TNtResponse;
  const PeerChallenge, AuthenticatorChallenge: TMsChapChallenge; const UserName: string): string;
var
  Hash: TPasswordHash;
  HashHash: TMd4Digest;
  Context: TDigestContext;
  Digest: TDigestOutput;
  Challenge: array[0..7] of Byte;
  Index: Integer;
begin
  NtPasswordHash(Password, Hash);
  ComputeMd4(@Hash[0], 16, HashHash);
  BeginDigest(Context, DigestSha1);
  UpdateDigest(Context, @HashHash[0], 16);
  UpdateDigest(Context, @NtResponse[0], 24);
  UpdateDigest(Context, PByte(PChar(Magic1)), Length(Magic1));
  FinishDigest(Context, Digest);
  ChallengeHash(PeerChallenge, AuthenticatorChallenge, UserName, @Challenge[0]);
  BeginDigest(Context, DigestSha1);
  UpdateDigest(Context, @Digest[0], 20);
  UpdateDigest(Context, @Challenge[0], 8);
  UpdateDigest(Context, PByte(PChar(Magic2)), Length(Magic2));
  FinishDigest(Context, Digest);
  Result := 'S=';
  for Index := 0 to 19 do
    Result := Result + IntToHex(Digest[Index], 2);
  FillChar(Hash, SizeOf(Hash), 0);
  FillChar(HashHash, SizeOf(HashHash), 0);
end;

function Packet(OpCode, Identifier: Byte; const Body: TBytes): TBytes;
var
  Total: Integer;
begin
  Total := 4 + Length(Body);
  Result := nil;
  SetLength(Result, Total);
  Result[0] := OpCode;
  Result[1] := Identifier;
  Result[2] := Total shr 8;
  Result[3] := Total and $FF;
  if Length(Body) > 0 then
    Move(Body[0], Result[4], Length(Body));
end;

function BuildMsChapChallenge(Identifier: Byte; const Challenge: TMsChapChallenge; const ServerName: string): TBytes;
var
  Body: TBytes;
begin
  SetLength(Body, 17 + Length(ServerName));
  Body[0] := 16;
  Move(Challenge[0], Body[1], 16);
  if ServerName <> '' then
    Move(ServerName[1], Body[17], Length(ServerName));
  Result := Packet(MsChapChallenge, Identifier, Body);
end;

function BuildMsChapResponse(Identifier: Byte; const PeerChallenge: TMsChapChallenge; const Response: TNtResponse;
  const UserName: string): TBytes;
var
  Body: TBytes;
begin
  SetLength(Body, 50 + Length(UserName));
  FillChar(Body[0], Length(Body), 0);
  Body[0] := 49;
  Move(PeerChallenge[0], Body[1], 16);
  Move(Response[0], Body[25], 24);
  if UserName <> '' then
    Move(UserName[1], Body[50], Length(UserName));
  Result := Packet(MsChapResponse, Identifier, Body);
end;

function BuildMsChapSuccess(Identifier: Byte; const Message: string): TBytes;
var
  Body: TBytes;
begin
  if Message = '' then
  begin
    Result := nil;
    SetLength(Result, 1);
    Result[0] := MsChapSuccess;
    Exit;
  end;
  SetLength(Body, Length(Message));
  Move(Message[1], Body[0], Length(Message));
  Result := Packet(MsChapSuccess, Identifier, Body);
end;

function BuildMsChapFailure(Identifier: Byte; const Message: string): TBytes;
var
  Body: TBytes;
begin
  SetLength(Body, Length(Message));
  if Message <> '' then
    Move(Message[1], Body[0], Length(Message));
  Result := Packet(MsChapFailure, Identifier, Body);
end;

end.
