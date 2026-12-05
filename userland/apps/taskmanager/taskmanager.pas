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
  taskmanager - the programs, processes and performance of the system

  taskmanager

  A window with four tabs:

    Programs     the programs with windows, by title: Switch To brings
                 one forward, End Program asks it to end and, if it has
                 not after a few seconds, offers to end it outright
    Processes    every process (this user's, or everybody's): name, id,
                 user, CPU, memory, threads, state, session and, from
                 View > Select Columns, how each is scheduled (priority
                 class, QoS, policy, priorities, affinity, group, the
                 processor and core it runs on, times, switches); sorted
                 by any column; "Show threads" lists the chosen
                 process's threads below; a right click offers End, End
                 now, Stop, Continue, Priority, Priority class, Quality
                 of service, Set affinity, Real-time policy, Move to
                 group and Properties
    Performance  graphs of how busy the processors were (all together,
                 or each one grouped by package and core: View > CPU
                 History) and of the memory in use over the last minute,
                 a summary of the processor (model, clock, driver,
                 profile, layout, caches, nodes, load) and the numbers
    Groups       the scheduling groups as a tree: use, weight, cap,
                 members, throttling; New, Edit, Delete

  It looks every second (View > Update Speed), and remembers its size,
  tab, sort and speed in the user's settings (group TaskManager). The
  desktop opens it from the Start menu, the taskbar's menu and
  Ctrl+Shift+Escape. Prints what happens, a line each:

    settings size W H, tab T, sort C ORDER, update MS   what it starts with
    tab NAME                the tab shown (programs, processes, performance,
                            groups)
    place NAME X Y          where something is on the screen (pixels): the
                            tabs, buttons, the first rows, menu items
    process PID NAME CPU KB the first rows of the Processes list after a look
    program WINDOW PID TITLE  the Programs list, when it changed
    cpu N% memory N%        after each look
    performance cpu N memory N processes N threads N
    graph NAME X Y W H      where a graph is (the Performance tab)
    sort COLUMN ORDER       the list sorted by a click on a header
    asked PID, ended-now PID, ended PID, stopped PID, continued PID,
    priority PID NICE, error TEXT, properties PID NAME THREADS KB
    not-responding PID      a program asked to end still runs
    group NAME USED WEIGHT QUOTA PERIOD MEMBERS THROTTLED
                            the Groups tab's groups, when they change
    affinity PID LIST, qos PID TID LEVEL, priority-class PID CLASS,
    realtime PID TID POLICY, moved PID GROUP
                            a scheduling change was made
    columns NAMES, cpu-history all|each, show-threads on|off
    exit                    the program ends

  The units are in userland/apps/taskmanager: TaskManager.MainWindow (menus,
  tabs, status bar, the update timer), TaskManager.ProgramsPage (and
  TaskManager.ProgramIcons, its windows' icons),
  TaskManager.ProcessesPage (TaskManager.ProcessColumns,
  TaskManager.ColumnsDialog, TaskManager.ThreadsPane),
  TaskManager.PerformancePage, TaskManager.GroupsPage,
  TaskManager.SchedulingActions (classes, QoS, and libsystempanels'
  affinity, real-time and group dialogs),
  TaskManager.Sampler (the looks and the shares), TaskManager.History,
  TaskManager.UsageGraph, TaskManager.ProcessActions (ending, stopping,
  priorities), TaskManager.EndWatch, TaskManager.PropertiesDialog,
  TaskManager.Formatting, TaskManager.Settings and TaskManager.Output.
}
program TaskManager;

{$mode objfpc}
{$H+}

uses
  Windowing.Windows,
  TaskManager.MainWindow;

var
  Window: TTaskManagerWindow;
begin
  Window := TTaskManagerWindow.Create;
  Window.Show;
  Window.Start;
  RunMessageLoop;
  Window.Free;
end.
