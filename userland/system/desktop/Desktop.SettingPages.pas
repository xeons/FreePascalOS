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
  The Control Panel's pages as the Start menu offers them: in the
  Control Panel's menu (shown as a menu) and among the search's
  results, each with the words it is found by and its icon (those of
  ControlPanel.PageList). Opening one runs `controlpanel PAGE`.
}
unit Desktop.SettingPages;

{$mode objfpc}
{$H+}

interface

type
  TSettingPage = record
    Caption: string;
    { The name `controlpanel` takes. }
    PageName: string;
    Keywords: string;
    IconName: string;
  end;

const
  SettingPages: array[0..14] of TSettingPage = (
    (Caption: 'Display'; PageName: 'display'; Keywords: 'screen resolution scale monitor mode';
      IconName: 'device-display'),
    (Caption: 'Mouse'; PageName: 'mouse'; Keywords: 'pointer speed buttons double click';
      IconName: 'device-mouse'),
    (Caption: 'Touchpad'; PageName: 'touchpad'; Keywords: 'trackpad tap click scroll gestures swipe pinch palm';
      IconName: 'device-touchpad'),
    (Caption: 'Keyboard'; PageName: 'keyboard'; Keywords: 'layout repeat typing language';
      IconName: 'device-keyboard'),
    (Caption: 'Sound'; PageName: 'sound'; Keywords: 'audio volume speakers output';
      IconName: 'status-sound-on'),
    (Caption: 'Date and Time'; PageName: 'datetime'; Keywords: 'clock time zone calendar';
      IconName: 'app-calendar'),
    (Caption: 'Network'; PageName: 'network'; Keywords: 'internet wifi wireless ethernet address dns';
      IconName: 'network'),
    (Caption: 'Users'; PageName: 'users'; Keywords: 'accounts password user groups';
      IconName: 'app-contacts'),
    (Caption: 'Screen Lock'; PageName: 'lock'; Keywords: 'lock screen saver password idle';
      IconName: 'action-lock'),
    (Caption: 'Appearance'; PageName: 'appearance'; Keywords: 'theme accent colour color dark look personalize';
      IconName: 'app-themes'),
    (Caption: 'Desktop background'; PageName: 'background'; Keywords: 'wallpaper picture slideshow personalize';
      IconName: 'file-image'),
    (Caption: 'Power'; PageName: 'power'; Keywords: 'battery sleep suspend energy profile';
      IconName: 'status-ac-power'),
    (Caption: 'Laptop'; PageName: 'laptop';
      Keywords: 'battery health charge limit lid brightness fan fans temperature sensors embedded controller';
      IconName: 'status-battery-full'),
    (Caption: 'Thunderbolt and USB4'; PageName: 'usb4';
      Keywords: 'thunderbolt usb4 usb-c dock tunnel pcie displayport external gpu approve devices';
      IconName: 'drive-usb'),
    (Caption: 'Processors'; PageName: 'processors'; Keywords: 'cpu cores performance';
      IconName: 'device-processor'));

implementation

end.
