#ifndef AppVersion
  #define AppVersion "3.4.6"
#endif

[Setup]
AppId={{B3E47B5E-8B5D-4A84-9F1A-2B9E6D4C0011}}
AppName=smartprintpk
AppVersion={#AppVersion}
AppVerName=smartprintpk v{#AppVersion}
AppPublisher=smartprintpk
DefaultDirName={localappdata}\Programs\smartprintpk
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
OutputDir=..\dist
OutputBaseFilename=smartprintpk-Setup
SetupIconFile=..\assets\smartprintpk.ico
UninstallDisplayIcon={app}\smartprintpk.exe
UninstallDisplayName=smartprintpk Print Server
Compression=lzma2/fast
SolidCompression=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=force
RestartApplications=no

[Files]
Source: "..\dist\smartprintpk\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autodesktop}\smartprintpk"; Filename: "{app}\smartprintpk.exe"; Parameters: "--no-install"; IconFilename: "{app}\smartprintpk.exe"
Name: "{autoprograms}\smartprintpk"; Filename: "{app}\smartprintpk.exe"; Parameters: "--no-install"; IconFilename: "{app}\smartprintpk.exe"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "smartprintpk"; ValueData: """{app}\smartprintpk.exe"" --background --no-install"; Flags: uninsdeletevalue

[UninstallRun]
Filename: "taskkill.exe"; Parameters: "/F /IM smartprintpk.exe /T"; Flags: runhidden; RunOnceId: "StopSmartPrintOnUninstall"

[Run]
Filename: "{app}\smartprintpk.exe"; Parameters: "{param:LAUNCHARGS|--no-install}"; Description: "Open smartprintpk now"; Flags: nowait postinstall runascurrentuser

[Code]
function InitializeSetup(): Boolean;
var
  ResultCode: Integer;
begin
  Exec('taskkill.exe', '/F /IM smartprintpk.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(800);
  Result := True;
end;
