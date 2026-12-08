; Inno Setup 6 script to package the compiled Viola Cafe Windows Cashier release
; folder into a single-click Windows installer (Viola_Cafe_Setup.exe).
; Run on Windows after: .\scripts\build_windows_pilot.ps1

#define MyAppName "Viola Cafe POS"
#define MyAppVersion "1.0.0-pilot"
#define MyAppPublisher "Viola Cafe Hospitality"
#define MyAppExeName "viola_cafe_app.exe"

[Setup]
AppId={{7C84B2A5-1102-49E6-9F63-8011A4E5D201}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\Viola Cafe POS
DefaultGroupName={#MyAppName}
OutputDir=..\dist
OutputBaseFilename=Viola_Cafe_Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional icons:"

[Files]
Source: "..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent
