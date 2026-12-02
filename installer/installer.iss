; Inno Setup: مثبّت Windows واحد (EXE) من مخرجات flutter build windows
[Setup]
AppName=المستمسكات العراقية
AppVersion=1.0.0
DefaultDirName={autopf}\Mustamsakat
DefaultGroupName=المستمسكات العراقية
OutputBaseFilename=MustamsakatSetup
Compression=lzma
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs

[Icons]
Name: "{group}\المستمسكات العراقية"; Filename: "{app}\mustamsakat.exe"
Name: "{autodesktop}\المستمسكات العراقية"; Filename: "{app}\mustamsakat.exe"
