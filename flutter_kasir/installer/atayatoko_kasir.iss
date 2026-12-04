#define MyAppName "ATAYATOKO Kasir"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "ATAYATOKO"
#define MyAppURL "https://atayatoko.aty0.com"
#define MyAppExeName "atayatoko_kasir.exe"

[Setup]
AppId={{8D4F5A21-7C39-4E8B-9C41-ATAYATOKOPOS01}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
DefaultDirName={autopf}\ATAYATOKO Kasir
DisableProgramGroupPage=yes
OutputDir=..\dist
OutputBaseFilename=ATAYATOKO-Kasir-Setup-{#MyAppVersion}
Compression=lzma
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

