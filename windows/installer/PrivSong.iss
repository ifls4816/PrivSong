; The installer, for everyone on the PC: neither the program, its data nor its shortcuts go into a
; user's folder, which takes administrator rights once. package.ps1 passes the version.

#ifndef Version
  #define Version "0.0.0"
#endif
#ifndef Display
  #define Display Version
#endif

[Setup]
AppId={{6E0B1C3B-52C4-4B0E-9C55-9A6B0C1E7D21}
AppName=私音
AppVersion={#Display}
AppVerName=私音 {#Display}
AppPublisher=PrivSong
VersionInfoVersion={#Version}
DefaultDirName={autopf}\PrivSong
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
SetupIconFile=..\assets\icon.ico
UninstallDisplayIcon={app}\PrivSong.exe
UninstallDisplayName=私音
OutputDir=..\dist
OutputBaseFilename=PrivSong-windows-{#Display}-setup
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
; The running app is asked to close, and saves what it was playing, before it's replaced.
CloseApplications=force
RestartApplications=no

[Languages]
Name: "zh"; MessagesFile: "compiler:Default.isl,ChineseSimplified.isl"

[Tasks]
Name: "desktop"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Dirs]
; Every user may add a folder here; the app makes one per user that the others can't open. The
; program itself stays read-only, as usual under Program Files. Uninstalling leaves what's in here.
Name: "{app}\PrivSong-data"; Permissions: users-modify

[Files]
Source: "..\dist\PrivSong.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
; The same id the app gives itself: it puts the name and icon on Windows' media controls.
Name: "{autoprograms}\私音"; Filename: "{app}\PrivSong.exe"; AppUserModelID: "PrivSong.Windows"
Name: "{autodesktop}\私音"; Filename: "{app}\PrivSong.exe"; AppUserModelID: "PrivSong.Windows"; Tasks: desktop

[Run]
Filename: "{app}\PrivSong.exe"; Description: "{cm:LaunchProgram,私音}"; Flags: nowait postinstall skipifsilent
