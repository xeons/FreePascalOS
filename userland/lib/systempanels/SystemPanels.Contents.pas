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
  The contents of libsystempanels.so: the views and dialogs of the
  system's own settings that the Control Panel and the task manager
  share - the processors' layout (a model, its drawing, an affinity
  dialog), scheduling groups (a list and the dialogs that make and
  change them), real-time policies, the words for all of it, and the
  changes made as an administrator through the system settings service.
  Compiling this unit compiles all of them.
}
unit SystemPanels.Contents;

{$mode objfpc}

interface

uses
  SystemPanels.Report,
  SystemPanels.PasswordDialog,
  SystemPanels.Administrator,
  SystemPanels.BluetoothPairing,
  SystemPanels.ProcessorLayout,
  SystemPanels.DiagramGeometry,
  SystemPanels.SchedulingText,
  SystemPanels.ProcessorDiagram,
  SystemPanels.GroupList,
  SystemPanels.GroupDialog,
  SystemPanels.AffinityDialog,
  SystemPanels.RealTimeDialog;

implementation

end.
