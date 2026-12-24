{ The checks of TpmTisTest (included). }

procedure CheckSetup;
var
  Tis: TTpmTis;
  Transport: TTpmTransport;
  Start: QWord;
begin
  ResetChip($001B8086);
  PrepareTis(Tis, Transport);
  CheckNumber(SetUpTpmTis(Tis, Transport), 0, 'TIS set up');
  CheckNumber(Tis.DeviceVendor, $001B8086, 'DID_VID');
  Check(Tis.IsTpm2, 'tpm2_probe: a TPM 2.0 tag');
  CheckNumber(Tis.Revision, 1, 'RID');
  Check(not Tis.ItpmWorkaround, 'no iTPM flaw');
  Check(not Logged('Detected an iTPM'), 'no iTPM detected');
  CheckNumber(InterruptEnable, $100 or $87, 'the interrupt sources from the capabilities, the global enable off');
  CheckNumber(Tis.TimeoutC, 750, 'timeout C before the bootstrap: TIS_TIMEOUT_C_MAX');
  CheckNumber(Tis.TimeoutD, 750, 'timeout D before the bootstrap');
  CheckNumber(ActiveLocality, -1, 'the locality given up after the setup');
  CheckNumber(Tis.LocalityCount, 0, 'no locality users left');

  { The bootstrap over the FIFO; TPM 2.0's timeouts after. }
  CheckNumber(TpmBootstrap(Transport), 0, 'bootstrapped over TIS');
  CheckNumber(Tis.TimeoutA, 750, 'timeout A');
  CheckNumber(Tis.TimeoutB, 4000, 'timeout B');
  CheckNumber(Tis.TimeoutC, 200, 'timeout C: TPM2_TIMEOUT_C');
  CheckNumber(Tis.TimeoutD, 30, 'timeout D: TPM2_TIMEOUT_D');
  CheckNumber(Transport.CommandCount, 1, 'the command attributes read');
  CheckNumber(Transport.Banks.Count, 2, 'two PCR banks');
  CheckNumber(Transport.Banks.Banks[0].DigestBytes, 24, 'the unknown bank sized from PCR 0');
  CheckNumber(ActiveLocality, -1, 'the locality given up after the bootstrap');

  { A chip that never shows access valid. }
  ResetChip($001B8086);
  NeverValid := True;
  PrepareTis(Tis, Transport);
  Start := Now;
  CheckNumber(SetUpTpmTis(Tis, Transport), TpmErrorNoDevice, 'no access valid: ENODEV');
  Check(Now - Start >= 750, 'waited timeout A for it');
  { The caller logs "init failed", then removes (out_err). }
  RemoveTpmTis(Tis);
  CheckNumber(InterruptEnable and TisGlobalInterruptEnable, 0, 'tpm_tis_remove cleared the global enable');

  { A TPM 1.2. }
  ResetChip($001B8086);
  Tpm12 := True;
  PrepareTis(Tis, Transport);
  CheckNumber(SetUpTpmTis(Tis, Transport), 0, 'a TPM 1.2 sets up');
  Check(not Tis.IsTpm2, 'its tag is not TPM 2.0''s');
end;

procedure CheckCommands;
var
  Tis: TTpmTis;
  Transport: TTpmTransport;
  Buffer: TTpmBuffer;
  Random: array[0..15] of Byte;
begin
  ResetChip($001B8086);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  CheckNumber(TpmStartChip(Transport), 0, 'chip started');
  CheckNumber(ActiveLocality, 0, 'locality 0 active');
  CheckNumber(Tis.LocalityCount, 1, 'one user');
  { Nested: the locality is not asked for again. }
  RequestWrites := 0;
  CheckNumber(Transport.Operations.RequestLocality(@Tis, 0), 0, 'a second user');
  CheckNumber(RequestWrites, 0, 'no second requestUse');
  Transport.Operations.RelinquishLocality(@Tis, 0);
  CheckNumber(ActiveLocality, 0, 'still active with one user');

  { A 22-byte command in bursts of 8, its answer read in bursts. }
  Burst := 8;
  TpmBuildGetCommandAttributes(Buffer, 1);
  GoWrites := 0;
  ReadyWrites := 0;
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, nil), 0, 'GetCapability over TIS');
  CheckNumber(SentBytes, 22, 'all 22 bytes in the FIFO before tpmGo');
  CheckNumber(GoWrites, 1, 'tpmGo once');
  CheckNumber(Buffer.Length, 23, 'the 23-byte answer');
  CheckNumber(ReadyWrites, 1, 'commandReady after the answer only (the chip was ready)');

  { Data left over: the answer read again with responseRetry. }
  LeftOverOnce := True;
  RetryWrites := 0;
  TpmBuildGetCommandAttributes(Buffer, 1);
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, nil), 0, 'an answer with data left over');
  Check(Logged('Error left over data'), '"Error left over data"');
  CheckNumber(RetryWrites, 1, 'responseRetry once');
  CheckNumber(Buffer.Length, 23, 'the answer read again whole');

  { Random numbers through the transport. }
  CheckNumber(TpmGetRandom(Transport, @Random[0], 8), TpmErrorFault, 'a GetRandom answer without bytes');

  { A command never done: cancelled with commandReady. }
  NeverDone := True;
  ReadyWrites := 0;
  TpmBuildGetCommandAttributes(Buffer, 1);
  CheckNumber(TpmTransmit(Transport, Buffer), TpmErrorTimedOut, 'a command never done: ETIME');
  Check(Logged('Operation Timed out'), '"Operation Timed out"');
  Check(ReadyWrites >= 1, 'cancelled with commandReady');
  NeverDone := False;

  { A zero burst count. }
  ZeroBurst := True;
  TpmBuildGetCommandAttributes(Buffer, 1);
  CheckNumber(TpmTransmit(Transport, Buffer), TpmErrorBusy, 'a zero burst count: EBUSY');
  Check(Logged('Unable to read burstcount'), '"Unable to read burstcount"');
  ZeroBurst := False;
  TpmStopChip(Transport);
  CheckNumber(ActiveLocality, -1, 'the locality given up when stopped');
  Check(RelinquishWrites >= 1, 'activeLocality written to give it up');

  { The PCR allocation's -EFAULT after an unknown bank is kept. }
  BadPcrs := True;
  CheckNumber(TpmStartChip(Transport), 0, 'chip started again');
  CheckNumber(TpmReadPcrAllocation(Transport), TpmErrorFault, 'a selection past the answer: EFAULT');
  CheckNumber(Transport.Banks.Count, 1, 'the unknown bank before it kept');
  TpmStopChip(Transport);
end;

procedure CheckFaults;
var
  Tis: TTpmTis;
  Transport: TTpmTransport;
  Buffer: TTpmBuffer;
  Start: QWord;
begin
  { A locality never granted: timeout A in 5 ms polls. }
  ResetChip($001B8086);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  NeverGrant := True;
  Start := Now;
  Check(TpmStartChip(Transport) < 0, 'a locality never granted fails');
  Check(Now - Start >= 750, 'after timeout A');
  NeverGrant := False;

  { The invalid status (no locality: FFh) is logged once and reads 0. }
  LogCount := 0;
  CheckNumber(Transport.Operations.Status(@Tis), 0, 'FFh reads as 0');
  CheckNumber(Transport.Operations.Status(@Tis), 0, 'again');
  CheckNumber(CountLogged('invalid TPM_STS.x'), 1, 'logged once');

  { Intel's iTPM, its dataExpect wrong for TPM 1.2's GetTicks only:
    probe_itpm sends it without, then with the workaround. }
  ResetChip($001B8086);
  ItpmFlawOld := True;
  PrepareTis(Tis, Transport);
  CheckNumber(SetUpTpmTis(Tis, Transport), 0, 'an iTPM sets up');
  Check(Tis.ItpmWorkaround, 'the iTPM workaround on');
  Check(Logged('Detected an iTPM.'), '"Detected an iTPM."');
  Check(Logged('TPM_STS_DATA_EXPECT should be set'), 'the first try saw no dataExpect');
  CheckNumber(ActiveLocality, -1, 'the probe gave the locality up');
  { dataExpect wrong for every command: tpm2_probe, before the iTPM
    probe, fails as in Linux, unless INTC0102 asked for the
    workaround. }
  ResetChip($001B8086);
  ItpmFlaw := True;
  PrepareTis(Tis, Transport);
  CheckNumber(SetUpTpmTis(Tis, Transport), TpmErrorIo, 'a flawed chip without the workaround: EIO');
  Check(Logged('Exhausted 50 tpm_tis_send_data retries'), 'its sends exhausted');
  ResetChip($001B8086);
  ItpmFlaw := True;
  PrepareTis(Tis, Transport);
  Tis.ItpmWorkaround := True;
  CheckNumber(SetUpTpmTis(Tis, Transport), 0, 'the same chip with INTC0102''s workaround');

  { Infineon: stsValid lost gives -EAGAIN, sent again 50 times. }
  ResetChip($000B15D1);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  Check(Tis.StatusValidRetry, 'Infineon: stsValid retry');
  TpmStartChip(Transport);
  DropValid := True;
  TpmBuildGetCommandAttributes(Buffer, 1);
  CheckNumber(TpmTransmit(Transport, Buffer), TpmErrorTryAgain, 'stsValid never back: EAGAIN');
  Check(Logged('Exhausted 50 tpm_tis_send_data retries'), '"Exhausted 50 tpm_tis_send_data retries"');
  DropValid := False;
  TpmStopChip(Transport);
end;

procedure CheckVendors;
var
  Tis: TTpmTis;
  Transport: TTpmTransport;
  Operations: TTpmTransportOperations;
begin
  GetTisOperations(Operations);
  CheckNumber(Operations.CompleteMask, $90, 'complete: dataAvail and stsValid');
  ResetChip($001B8086);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  Check(Operations.RequestCanceled(@Tis, TisStatusCommandReady), 'commandReady alone: cancelled');
  Check(not Operations.RequestCanceled(@Tis, TisStatusValid or TisStatusCommandReady), 'valid and ready: not');
  ResetChip($00FE1050);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  Check(Tis.SettleAfterRelinquish, 'Winbond 00FEh settles after relinquishing');
  Check(Operations.RequestCanceled(@Tis, TisStatusValid), 'Winbond: valid alone cancelled');
  Check(Operations.RequestCanceled(@Tis, TisStatusValid or TisStatusCommandReady), 'Winbond: valid and ready');
  ResetChip($0000104A);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  Check(not Operations.RequestCanceled(@Tis, TisStatusValid), 'STM: valid alone not');
  Check(Operations.RequestCanceled(@Tis, TisStatusValid or TisStatusCommandReady), 'STM: valid and ready');
  ResetChip($32041114);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  CheckNumber(Tis.PollMinimumMicroseconds, 14700, 'Atmel: TIS_TIMEOUT_MIN_ATML');
  CheckNumber(TisPollMilliseconds(Tis), 15, 'Atmel: status polls every 15 ms');
  ResetChip($001B8086);
  PrepareTis(Tis, Transport);
  SetUpTpmTis(Tis, Transport);
  CheckNumber(TisPollMilliseconds(Tis), 1, 'others: status polls every 1 ms (100-500 us)');
end;
