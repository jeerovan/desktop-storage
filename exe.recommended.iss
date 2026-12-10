; Build the Flutter Windows x64 release first. Compile from a VS 2022
; Developer Command Prompt, or pass /DCrtDir="path\to\x64\Microsoft.VC143.CRT".
#define ProductName "Desktop Storage"
#define AppExe "desktop_storage.exe"
#define ReleaseDir "build\windows\x64\runner\Release"
#define ReleasePath AddBackslash(SourcePath) + ReleaseDir + "\"
#if !FileExists(ReleasePath + AppExe) || !FileExists(ReleasePath + "storage_fs.exe") || !FileExists(ReleasePath + "data\app.so")
  #error Build the complete Flutter Windows x64 release before compiling Setup.
#endif
#define AppFileVersion GetVersionNumbersString(ReleasePath + AppExe)
#ifndef CrtDir
  #define CrtDir AddBackslash(GetEnv("VCToolsRedistDir")) + "x64\Microsoft.VC143.CRT"
#endif
#if !FileExists(AddBackslash(CrtDir) + "vcruntime140.dll") || !FileExists(AddBackslash(CrtDir) + "msvcp140.dll") || !FileExists(AddBackslash(CrtDir) + "vcruntime140_1.dll")
  #error Specify the x64 VC redistributable CRT directory for the release toolset with /DCrtDir.
#endif

[Setup]
; The original installer used AppName=Storage and the default AppId.
AppId=Storage
AppName={#ProductName}
AppVersion={#AppFileVersion}
VersionInfoVersion={#AppFileVersion}
DefaultDirName={autopf}\{#ProductName}
DefaultGroupName={#ProductName}
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=build\distribution
OutputBaseFilename=Desktop-Storage-{#AppFileVersion}-Windows-x64-Setup
SetupIconFile=windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
Compression=lzma2
SolidCompression=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#CrtDir}\*.dll"; DestDir: "{app}"
Source: "LICENSE"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
Type: files; Name: "{group}\Storage.lnk"; Check: IsOldHelperShortcut('{group}\Storage.lnk')
Type: files; Name: "{autodesktop}\Storage.lnk"; Check: IsOldHelperShortcut('{autodesktop}\Storage.lnk')

[Icons]
Name: "{group}\{#ProductName}"; Filename: "{app}\{#AppExe}"; WorkingDir: "{app}"
Name: "{autodesktop}\{#ProductName}"; Filename: "{app}\{#AppExe}"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "Launch {#ProductName}"; WorkingDir: "{app}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
function IsOldHelperShortcut(Path: String): Boolean;
var
  Shell, Shortcut: Variant;
begin
  Result := False;
  Path := ExpandConstant(Path);
  if not FileExists(Path) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(Path);
    Result := CompareText(Shortcut.TargetPath, ExpandConstant('{app}\storage_fs.exe')) = 0;
  except
    Log('Could not inspect old shortcut: ' + Path);
  end;
end;
