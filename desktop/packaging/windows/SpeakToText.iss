; Inno Setup script for the SpeakToText Windows installer.
; Expects PyInstaller --onedir output at desktop\dist\SpeakToText\.
; Build: iscc /DAppVersion=0.1.0 packaging\windows\SpeakToText.iss  (run from desktop\)

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{4DCFEB05-5A95-4B04-A024-C827A3733485}
AppName=SpeakToText
AppVersion={#AppVersion}
AppPublisher=SpeakToText
DefaultDirName={autopf}\SpeakToText
DefaultGroupName=SpeakToText
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\dist
OutputBaseFilename=SpeakToText-{#AppVersion}-Windows-x64-Setup
UninstallDisplayIcon={app}\SpeakToText.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\..\dist\SpeakToText\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\SpeakToText"; Filename: "{app}\SpeakToText.exe"
Name: "{group}\{cm:UninstallProgram,SpeakToText}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\SpeakToText"; Filename: "{app}\SpeakToText.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\SpeakToText.exe"; Description: "{cm:LaunchProgram,SpeakToText}"; Flags: nowait postinstall skipifsilent
