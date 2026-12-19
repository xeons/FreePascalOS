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
  The contents of libinstallation.so: an installation of the running
  system onto another disk, carried out from a plan (Installation.Plan)
  that the graphical installer (installer) and the text one (setup,
  also from an answers file) fill in: disk preparation (guided or
  manual, over libpartitions and libformatting), the system's copy,
  the boot files and the firmware's boot entry, the mount table, the
  settings and the user account; and the first-boot setup of a
  preinstalled system, from the same plan without its disk
  (Installation.FirstBootSetup). docs/architecture/installer.md.

  Compiling this unit compiles every unit of the library; programs use
  the individual units.
}
unit Installation.Contents;

{$mode objfpc}

interface

uses
  Installation.Plan,
  Installation.Sizes,
  Installation.Answers,
  Installation.Progress,
  Installation.Files,
  Installation.Choices,
  Installation.LiveSystem,
  Installation.DiskSurvey,
  Installation.GuidedLayout,
  Installation.DiskPreparation,
  Installation.DiskPreview,
  Installation.TargetVolumes,
  Installation.SystemCopy,
  Installation.LiveLeftovers,
  Installation.BootFiles,
  Installation.MountTable,
  Installation.SystemSettings,
  Installation.UserAccount,
  Installation.Programs,
  Installation.Packages,
  Installation.BootEntry,
  Installation.Summary,
  Installation.Runner,
  Installation.FirstBootSetup;

implementation

end.
