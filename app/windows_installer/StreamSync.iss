; StreamSync Windows installer.
; Build: ISCC.exe app\windows_installer\StreamSync.iss  (produces
; StreamSync-Windows-Setup.exe at the repo root, which is what the landing
; page and the GitHub release hand out).
; Also registers the streamsync:// protocol so invite links open the app.

#define MyAppName "StreamSync"
#define MyAppVersion "1.9.1"
#define MyAppPublisher "StreamSync"
#define MyAppExeName "StreamSync.exe"

[Setup]
AppId={{B7E4C1D2-5A8F-4E3B-9C60-2F1A7D8E4B51}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
VersionInfoVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
CloseApplications=yes
DefaultDirName={autopf}\{#MyAppName}
DisableProgramGroupPage=yes
; Install per-user so no UAC prompt appears and the streamsync:// protocol
; can be registered under HKCU.
PrivilegesRequired=lowest
OutputBaseFilename=StreamSync-Windows-Setup
OutputDir=..\..
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\{#MyAppExeName}
SetupIconFile=..\windows\runner\resources\app_icon.ico

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
Root: HKA; Subkey: "Software\Classes\streamsync"; ValueType: string; ValueData: "URL:StreamSync Protocol"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\streamsync"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\streamsync\shell\open\command"; ValueType: string; ValueData: """{app}\{#MyAppExeName}"" ""%1"""

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
; The in-app updater installs silently and then quits, so the app has to come
; back on its own once the files are in place.
Filename: "{app}\{#MyAppExeName}"; Flags: nowait; Check: WizardSilent
