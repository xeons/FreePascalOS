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
  The contents of libcontrols.so: the controls programs build windows
  from, and the base (Controls.Base) to make new ones.
}
unit Controls.Contents;

{$mode objfpc}

interface

uses
  Controls.Keys,
  Controls.DragData,
  Controls.ControlLooks,
  Controls.ScrollInfo,
  Controls.TabOrdering,
  Controls.TextFilters,
  Controls.Orientation,
  Controls.BidiText,
  Controls.OrientedPainting,
  Controls.Base,
  Controls.Caret,
  Controls.FadeLevels,
  Controls.Fades,
  Controls.TabPainting,
  Controls.MenuPlacement,
  Controls.CanvasControl,
  Controls.MdiArrangement,
  Controls.MdiArea,
  Controls.Text,
  Controls.Window,
  Controls.Labels,
  Controls.Panels,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.Buttons,
  Controls.Toggles,
  Controls.Clipboard,
  Controls.SystemClipboard,
  Controls.ImageClipboard,
  Controls.EditCommands,
  Controls.EditBox,
  Controls.PasswordBox,
  Controls.ProgressBar,
  Controls.ScrollBar,
  Controls.Slider,
  Controls.StatusBar,
  Controls.ListBox,
  Controls.TextPositions,
  Controls.TextUndo,
  Controls.TextWrap,
  Controls.TextSearch,
  Controls.TextLayout,
  Controls.TextView,
  Controls.TextEdit,
  Controls.Popups,
  Controls.ComboBox,
  Controls.MenuBand,
  Controls.HeaderBands,
  Controls.Menus,
  Controls.ToolBar,
  Controls.CustomToolBars,
  Controls.ToolbarPalette,
  Controls.PreferencesWindow,
  Controls.SuggestionPopup,
  Controls.TabControl,
  Controls.TreeView,
  Controls.PictureGrid,
  Controls.FileIcons,
  Controls.Icons,
  Controls.ListItems,
  Controls.ListEditing,
  Controls.TypeAhead,
  Controls.ListSorting,
  Controls.ListViewLayout,
  Controls.ListViewPainting,
  Controls.ListViewBase,
  Controls.ListView,
  Controls.NaturalOrder,
  Controls.ItemViewItems,
  Controls.ItemViewLayout,
  Controls.ItemViewPainting,
  Controls.ItemViewBase,
  Controls.ItemView,
  Controls.ThumbnailCache,
  Controls.ThumbnailLoader,
  Controls.PreviewHost,
  Controls.Dialogs,
  Controls.MessageBoxes,
  Controls.Tooltips,
  Controls.TimerQueue,
  Controls.Timers,
  Controls.FramePacing,
  Controls.FrameTimer,
  Controls.KeyStates,
  Controls.HintTiming,
  Controls.Hints,
  Controls.PaintBox,
  Controls.ImageSizes,
  Controls.ImageEffects,
  Controls.ImageList,
  Controls.PictureGeometry,
  Controls.PictureBox,
  Controls.Splitter,
  Controls.LayoutRules,
  Controls.FlowArrangement,
  Controls.TableArrangement,
  Controls.SplitRules,
  Controls.FlowPanel,
  Controls.TablePanel,
  Controls.SplitContainer,
  Controls.ScrollBox,
  Controls.FileLists,
  Controls.SystemDrag,
  Controls.CommonDialogs,
  Controls.FileNames,
  Controls.FolderListing,
  Controls.FileDialog,
  Controls.ColorDialog,
  Controls.FontDialog,
  Controls.FindDialog,
  Controls.CheckMarks,
  Controls.CheckedListBox,
  Controls.AutoRepeat,
  Controls.SpinButtons,
  Controls.NumericValues,
  Controls.NumericUpDown,
  Controls.CalendarDates,
  Controls.CalendarLayout,
  Controls.Calendar,
  Controls.DateFormats,
  Controls.DateTimePicker,
  Controls.ChartScale,
  Controls.ChartFormat,
  Controls.ChartSeries,
  Controls.ChartAxes,
  Controls.ChartModel,
  Controls.ChartValues,
  Controls.ChartPalette,
  Controls.ChartStyle,
  Controls.ChartLegend,
  Controls.ChartLayout,
  Controls.ChartAxisPainting,
  Controls.ChartSeriesPainting,
  Controls.ChartPiePainting,
  Controls.ChartHitTesting,
  Controls.ChartTooltip,
  Controls.ChartPainting,
  Controls.Charts,
  Controls.IconFiles,
  Controls.IconTheme,
  Controls.WindowIcons,
  Controls.FileTypeIcons,
  Controls.PartPainting,
  Controls.TabStripLayout,
  Controls.TabStrip,
  Controls.SuggestionList,
  Controls.BreadcrumbLayout,
  Controls.BreadcrumbBar,
  Controls.CommandLayout,
  Controls.CommandBar,
  Controls.TransferRates,
  Controls.ThroughputGraph,
  Controls.DisclosureButton,
  Controls.ProgressDialog;

implementation

end.
