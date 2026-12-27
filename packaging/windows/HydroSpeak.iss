; HydroSpeak Windows 安装包（Inno Setup 6）。CI 里用：ISCC /DAppVersion=0.6.1 /DBuildNumber=12 HydroSpeak.iss
#ifndef AppVersion
  #define AppVersion "0.6.1"
#endif
#ifndef BuildNumber
  #define BuildNumber "0"
#endif

[Setup]
AppId={{2C6C1D2B-7F0B-4B8C-9E57-8A1E7D3B9F11}
AppName=HydroSpeak
AppVersion={#AppVersion}.{#BuildNumber}
AppVerName=HydroSpeak {#AppVersion} (build {#BuildNumber})
AppPublisher=longjs404
DefaultDirName={localappdata}\Programs\HydroSpeak
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=HydroSpeak-Setup-{#AppVersion}
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\HydroSpeak.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "..\..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "portable.txt"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
; AppUserModelID 与应用里通知设置一致，Windows 通知才会显示应用名和图标
Name: "{autoprograms}\HydroSpeak"; Filename: "{app}\HydroSpeak.exe"; AppUserModelID: "Longjs.HydroSpeak"
Name: "{autodesktop}\HydroSpeak"; Filename: "{app}\HydroSpeak.exe"; Tasks: desktopicon; AppUserModelID: "Longjs.HydroSpeak"

[Registry]
; hydrospeak:// 链接（LitDesk、ReviewMe 里点“去 HydroSpeak 精读”“打开句子本”），软件启动时也会自己登记
Root: HKCU; Subkey: "Software\Classes\hydrospeak"; ValueType: string; ValueName: ""; ValueData: "URL:HydroSpeak Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\hydrospeak"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\hydrospeak\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\HydroSpeak.exe"" ""%1"""

[Run]
Filename: "{app}\HydroSpeak.exe"; Description: "Launch HydroSpeak"; Flags: nowait postinstall skipifsilent
