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
  A small DHCP server (RFC 2131 4.3) for the hosts of a shared
  interface whose share asks for one (ShareFlagDhcpServer): the
  interface's own address is their router and DNS server (the
  forwarder), addresses come from NetworkService.DhcpAddressPool.

    DISCOVER -> OFFER of the client's address, the one it asks for, or
                the first free one (no answer when none is left)
    REQUEST  -> ACK if the address is the client's to have (selecting:
                only when it names this server; INIT-REBOOT, renewing,
                rebinding: when the address is in the range and free),
                else NAK (when it is this server's network to say)
    DECLINE  -> the address is kept from everyone for a while
    RELEASE  -> the address is free again

  It has a UDP socket on port 67 bound to the interface (broadcasts
  allowed) and broadcasts its answers to port 68: a client without an
  address could not be reached otherwise.
}
unit NetworkService.DhcpServer;

{$mode objfpc}
{$H+}

interface

uses
  Sys.InternetAddresses,
  NetworkService.DhcpAddressPool;

type
  TDhcpServer = class
  private
    FInterfaceName: string;
    FInterfaceIndex: LongWord;
    FAddress: TInternetAddress;
    FPrefixLength: LongWord;
    FDomainName: string;
    FSocket: Int64;
    FPool: TDhcpAddressPool;
    procedure Say(const Text: string);
    procedure HandleMessage(Data: PByte; Length: LongWord);
  public
    constructor Create(const InterfaceName: string; InterfaceIndex: LongWord; constref Address: TInternetAddress;
      PrefixLength, LeaseSeconds: LongWord; const DomainName: string);
    destructor Destroy; override;
    { False if port 67 could not be taken on the interface. }
    function Start: Boolean;
    procedure HandleReadable;
    procedure HandleDeadline(Now: QWord);
    { Same interface address: nothing to start again. }
    function Serves(constref Address: TInternetAddress; PrefixLength: LongWord): Boolean;
    property Socket: Int64 read FSocket;
    property InterfaceName: string read FInterfaceName;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Sockets,
  NetworkService.Log,
  NetworkService.DhcpMessages,
  NetworkService.DhcpServerMessages;

const
  ReceiveBufferBytes = 1536;
  FlagBroadcast = $8000;

function UptimeMilliseconds: QWord;
begin
  Result := QWord(KernelGetTime(TimeUptimeMilliseconds));
end;

function HardwareText(constref Hardware: TEthernetAddress): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      Result := Result + ':';
    Result := Result + LowerCase(IntToHex(Hardware[Index], 2));
  end;
end;

constructor TDhcpServer.Create(const InterfaceName: string; InterfaceIndex: LongWord;
  constref Address: TInternetAddress; PrefixLength, LeaseSeconds: LongWord; const DomainName: string);
begin
  inherited Create;
  FInterfaceName := InterfaceName;
  FInterfaceIndex := InterfaceIndex;
  FAddress := Address;
  FPrefixLength := PrefixLength;
  FDomainName := DomainName;
  FSocket := -1;
  FPool := TDhcpAddressPool.Create(Ipv4AddressValue(Address), PrefixLength, LeaseSeconds);
end;

destructor TDhcpServer.Destroy;
begin
  if FSocket >= 0 then
    CloseSocket(FSocket);
  FPool.Free;
  inherited Destroy;
end;

procedure TDhcpServer.Say(const Text: string);
begin
  NetworkService.Log.Say(FInterfaceName + ': DHCP server: ' + Text);
end;

function TDhcpServer.Serves(constref Address: TInternetAddress; PrefixLength: LongWord): Boolean;
begin
  Result := AddressesAreEqual(Address, FAddress) and (PrefixLength = FPrefixLength);
end;

function TDhcpServer.Start: Boolean;
var
  Error: LongInt;
begin
  FSocket := CreateSocket(AddressFamilyIPv4, SocketKindDatagram or SocketKindNonBlocking, ProtocolUdp);
  if FSocket < 0 then
  begin
    Say('cannot make a socket: ' + ErrorText(LongInt(-FSocket)));
    FSocket := -1;
    Exit(False);
  end;
  Error := SetSocketOption(FSocket, SocketOptionInterface, FInterfaceIndex);
  if Error = ErrorNone then
    Error := SetSocketOption(FSocket, SocketOptionBroadcast, 1);
  if Error = ErrorNone then
    Error := BindSocket(FSocket, MakeSocketAddress(AnyIpv4Address, DhcpServerPort));
  if Error <> ErrorNone then
  begin
    Say('cannot take port 67: ' + ErrorText(Error));
    CloseSocket(FSocket);
    FSocket := -1;
    Exit(False);
  end;
  Say('serving ' + AddressToText(Ipv4AddressFromValue(FPool.First)) + ' - ' +
    AddressToText(Ipv4AddressFromValue(FPool.Last)) + ', router and DNS ' + AddressToText(FAddress));
  Result := True;
end;

procedure TDhcpServer.HandleMessage(Data: PByte; Length: LongWord);
var
  Message: TDhcpClientMessage;
  Answer: TDhcpServerAnswer;
  Buffer: array[0..MaximumDhcpMessage - 1] of Byte;
  AnswerLength: LongWord;
  Now: QWord;
  Wanted: LongWord;
  Given: LongWord;
begin
  if not ParseDhcpClientMessage(Data, Length, Message) then
    Exit;
  Now := UptimeMilliseconds;
  FPool.Expire(Now);
  Answer.Kind := 0;
  Answer.TransactionId := Message.TransactionId;
  Answer.Flags := Message.Flags;
  Answer.HardwareAddress := Message.HardwareAddress;
  Answer.ClientAddress := AnyIpv4Address;
  Answer.YourAddress := AnyIpv4Address;
  Answer.ServerIdentifier := FAddress;
  Answer.LeaseSeconds := FPool.LeaseSeconds;
  Answer.PrefixLength := FPrefixLength;
  Answer.Router := FAddress;
  Answer.DnsServers := nil;
  SetLength(Answer.DnsServers, 1);
  Answer.DnsServers[0] := FAddress;
  Answer.DomainName := FDomainName;
  case Message.Kind of
    DhcpDiscover:
      begin
        Wanted := 0;
        if Message.HasRequestedAddress then
          Wanted := Ipv4AddressValue(Message.RequestedAddress);
        Given := FPool.Offer(Message.HardwareAddress, Wanted, Now);
        if Given = 0 then
        begin
          Say('no address left for ' + HardwareText(Message.HardwareAddress));
          Exit;
        end;
        Answer.Kind := DhcpOffer;
        Answer.YourAddress := Ipv4AddressFromValue(Given);
      end;
    DhcpRequest:
      begin
        { Selecting another server's offer: none of ours to answer. }
        if Message.HasServerIdentifier and not AddressesAreEqual(Message.ServerIdentifier, FAddress) then
          Exit;
        if Message.HasRequestedAddress then
          Wanted := Ipv4AddressValue(Message.RequestedAddress)
        else
          Wanted := Ipv4AddressValue(Message.ClientAddress);
        if FPool.Acknowledge(Message.HardwareAddress, Wanted, Now) then
        begin
          Answer.Kind := DhcpAcknowledge;
          Answer.YourAddress := Ipv4AddressFromValue(Wanted);
          Answer.ClientAddress := Message.ClientAddress;
          Say(AddressToText(Answer.YourAddress) + ' leased to ' + HardwareText(Message.HardwareAddress) +
            (' ' + Message.HostName));
        end
        else
        begin
          { INIT-REBOOT with an address of another network: not ours to
            refuse (RFC 2131 4.3.2) unless it is on this one. }
          if not Message.HasServerIdentifier and not AddressesSharePrefix(Ipv4AddressFromValue(Wanted), FAddress,
             FPrefixLength) then
            Exit;
          Answer.Kind := DhcpNegativeAcknowledge;
          Answer.Flags := Answer.Flags or FlagBroadcast;
        end;
      end;
    DhcpDecline:
      begin
        if Message.HasRequestedAddress then
        begin
          FPool.Decline(Message.HardwareAddress, Ipv4AddressValue(Message.RequestedAddress), Now);
          Say(AddressToText(Message.RequestedAddress) + ' declined by ' + HardwareText(Message.HardwareAddress));
        end;
        Exit;
      end;
    DhcpRelease:
      begin
        FPool.Release(Message.HardwareAddress, Ipv4AddressValue(Message.ClientAddress));
        Exit;
      end;
  else
    Exit;
  end;
  if not BuildDhcpServerAnswer(Answer, @Buffer[0], SizeOf(Buffer), AnswerLength) then
    Exit;
  SendSocketTo(FSocket, @Buffer[0], AnswerLength, SocketFlagDontWait,
    MakeSocketAddress(BroadcastIpv4Address, DhcpClientPort));
end;

procedure TDhcpServer.HandleReadable;
var
  Buffer: array[0..ReceiveBufferBytes - 1] of Byte;
  Received: Int64;
begin
  if FSocket < 0 then
    Exit;
  repeat
    Received := ReceiveOnSocket(FSocket, @Buffer[0], SizeOf(Buffer), SocketFlagDontWait);
    if Received <= 0 then
      Exit;
    HandleMessage(@Buffer[0], LongWord(Received));
  until FSocket < 0;
end;

procedure TDhcpServer.HandleDeadline(Now: QWord);
begin
  FPool.Expire(Now);
end;

end.
