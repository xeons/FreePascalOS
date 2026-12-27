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
  Who runs an SDIO card's interrupt handlers (Linux 7.3.7's
  drivers/mmc/core/sdio_irq.c): one worker thread per card.

  With the host's own SDIO interrupt (sdhci's, MMC_CAP_SDIO_IRQ with
  MMC_CAP2_SDIO_IRQ_NOTHREAD) the host holds the interrupt off when it
  fires and signals the card (sdio_signal_irq); the worker claims the
  host, runs the pending handlers and arms the interrupt again
  (sdio_irq_work, sdio_run_irqs, ack_sdio_irq). Without it the worker
  polls the CCCR's INTx as sdio_irq_thread does: every 10 ms at most,
  the period halved after a poll that ran a handler and grown by a
  millisecond after one that did not, a second's pause after an error.
}
unit Drivers.Mmc.SdioInterrupts;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Sdio;

{ The card's worker started (its WakeWorker set); False if no thread. }
function StartSdioInterruptWorker(Card: PSdioCard): Boolean;
{ The worker ended (its handlers released first by the caller). }
procedure StopSdioInterruptWorker(Card: PSdioCard);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Processes.Thread,
  Drivers.Mmc.Host;

const
  IdlePeriodMilliseconds = 10;
  ErrorPauseMilliseconds = 1000;
  ArmedWaitMilliseconds = 1000;
  StopWaitMilliseconds = 5000;

type
  PSdioWorker = ^TSdioWorker;
  TSdioWorker = record
    Card: PSdioCard;
    Wake: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
  end;

procedure WakeWorker(Card: PSdioCard);
begin
  if Card^.WorkerContext <> nil then
    SignalEvent(PSdioWorker(Card^.WorkerContext)^.Wake);
end;

procedure RunWorker(Context: Pointer);
var
  Worker: PSdioWorker;
  Card: PSdioCard;
  Host: PMmcHost;
  Period: QWord;
  Outcome: LongInt;
begin
  Worker := PSdioWorker(Context);
  Card := Worker^.Card;
  Host := Card^.Host;
  Period := IdlePeriodMilliseconds;
  while not Worker^.Stopping do
  begin
    if SdioHostHasInterrupt(Host) or (Card^.InterruptClaims = 0) then
      WaitForEventWithOptions(Worker^.Wake, ArmedWaitMilliseconds, False)
    else
      WaitForEventWithOptions(Worker^.Wake, Period, False);
    if Worker^.Stopping then
      Break;
    if Card^.InterruptClaims = 0 then
      Continue;
    ClaimMmcHost(Host);
    if SdioHostHasInterrupt(Host) then
    begin
      if Card^.InterruptPending then
        SdioRunInterrupts(Card);
      Outcome := 0;
    end
    else
      Outcome := SdioProcessPendingInterrupts(Card);
    ReleaseMmcHost(Host);
    if Outcome < 0 then
      SleepMilliseconds(ErrorPauseMilliseconds)
    else if Outcome > 0 then
    begin
      Period := Period div 2;
      if Period = 0 then
        Period := 1;
    end
    else
    begin
      Inc(Period);
      if Period > IdlePeriodMilliseconds then
        Period := IdlePeriodMilliseconds;
    end;
  end;
  SignalEvent(Worker^.Ended);
end;

function StartSdioInterruptWorker(Card: PSdioCard): Boolean;
var
  Worker: PSdioWorker;
begin
  Result := False;
  Worker := PSdioWorker(AllocateZeroedKernelMemory(SizeOf(TSdioWorker)));
  if Worker = nil then
    Exit;
  Worker^.Card := Card;
  InitializeEvent(Worker^.Wake, EventKindSynchronization, False);
  InitializeEvent(Worker^.Ended, EventKindNotification, False);
  Card^.WorkerContext := Worker;
  Card^.WakeWorker := @WakeWorker;
  if CreateSystemThread(@RunWorker, Worker, DefaultThreadPriority + 6, 'SdioInterrupts', False) = nil then
  begin
    Card^.WakeWorker := nil;
    Card^.WorkerContext := nil;
    FreeKernelMemory(Worker);
    Exit;
  end;
  Result := True;
end;

procedure StopSdioInterruptWorker(Card: PSdioCard);
var
  Worker: PSdioWorker;
begin
  Worker := PSdioWorker(Card^.WorkerContext);
  if Worker = nil then
    Exit;
  Worker^.Stopping := True;
  SignalEvent(Worker^.Wake);
  if WaitForEventWithOptions(Worker^.Ended, StopWaitMilliseconds, False) <> WaitSignaled then
    { Left allocated: the thread may still read it. }
    Exit;
  Card^.WakeWorker := nil;
  Card^.WorkerContext := nil;
  FreeKernelMemory(Worker);
end;

end.
