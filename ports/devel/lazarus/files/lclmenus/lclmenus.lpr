{ lclmenus: an LCL main menu, a pop-up menu and the common dialogs on
  FreePascalOS's own menus and dialogs (the freepascalos widget set). It
  tells what the user chose on its standard output, so tests can follow
  it. }
program lclmenus;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, MenusMain;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TMenusForm, MenusForm);
  Application.Run;
end.
