; One-click Windows installer for Murmur (Inno Setup 6).
;
; Installs for the current user only, so Windows doesn't ask for admin rights:
;   %LOCALAPPDATA%\Programs\Murmur\murmur.exe
; Adds a Start menu shortcut, can start Murmur when you sign in, and opens it when done.
; Uninstall from Settings > Apps. The speech model is removed too; settings are kept.
;
; Build (after `cargo build --release`):
;   iscc /DAppVersion=1.1.0 installer\murmur.iss      -> installer\Output\MurmurSetup.exe

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif

[Setup]
AppId={{0385A2D2-3F01-4B7D-9B70-E980BBE5BD78}
AppName=Murmur
AppVersion={#AppVersion}
AppVerName=Murmur {#AppVersion}
AppPublisher=Naymen21
AppPublisherURL=https://naymen21.github.io/murmur/
AppSupportURL=https://github.com/Naymen21/murmur/issues
VersionInfoVersion={#AppVersion}
VersionInfoDescription=Murmur installer
DefaultDirName={autopf}\Murmur
DefaultGroupName=Murmur
DisableProgramGroupPage=yes
DisableDirPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputBaseFilename=MurmurSetup
SetupIconFile=murmur.ico
UninstallDisplayIcon={app}\murmur.ico
UninstallDisplayName=Murmur
WizardStyle=modern
WizardSizePercent=100
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no

[Tasks]
Name: "startup"; Description: "Start Murmur when I sign in"; GroupDescription: "Options:"

[Files]
Source: "..\target\release\murmur.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "murmur.ico"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Murmur"; Filename: "{app}\murmur.exe"; IconFilename: "{app}\murmur.ico"; Comment: "Local voice dictation"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Murmur"; ValueData: """{app}\murmur.exe"""; Flags: uninsdeletevalue; Tasks: startup

[Run]
Filename: "{app}\murmur.exe"; Description: "Open Murmur now"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM murmur.exe"; Flags: runhidden; RunOnceId: "StopMurmur"

[UninstallDelete]
; The speech model (about 190 MB) downloaded on first run.
Type: filesandordirs; Name: "{localappdata}\Murmur\models"

[Messages]
FinishedLabel=Murmur is installed. It runs in the background: look for the coral icon near the clock.%n%nClick into any text box and hold Ctrl+Shift+Space to talk. The first time, Murmur downloads its speech model (about 190 MB).

[Code]
// Close a running Murmur first, so an update can replace murmur.exe.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM murmur.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Result := '';
end;
