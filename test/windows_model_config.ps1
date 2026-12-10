# Run from the project root in a signed-in Windows desktop session.
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path '.').Path
$flutter = (Get-Command flutter.bat).Source
$originalLocal = $env:LOCALAPPDATA
$originalCache = $env:PUB_CACHE
$fixture = Join-Path $env:TEMP ('desktop-storage-config-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
$export = Join-Path $fixture 'desktop-storage-models.json'
$driver = Start-Job -ArgumentList $project,$export -ScriptBlock {
    param($project, $export)
    $ErrorActionPreference = 'Stop'
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class FixtureChooser {
    private delegate bool Visit(IntPtr h, IntPtr data);
    [DllImport("user32")] private static extern bool EnumWindows(Visit callback, IntPtr data);
    [DllImport("user32")] private static extern bool EnumChildWindows(IntPtr parent, Visit callback, IntPtr data);
    [DllImport("user32")] private static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32")] private static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] private static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32")] private static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32",CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr h, StringBuilder name, int len);
    [DllImport("user32",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr h, StringBuilder name, int len);
    [DllImport("user32",CharSet=CharSet.Unicode)] private static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, string text);
    [DllImport("user32")] private static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
    public static IntPtr Submit(int pid, string phase, string path, IntPtr previous) {
        IntPtr selected=IntPtr.Zero;
        EnumWindows(delegate(IntPtr dialog,IntPtr ignored) {
            int owner; GetWindowThreadProcessId(dialog,out owner);
            if (owner!=pid || !IsWindowVisible(dialog) || dialog==previous) return true;
            var label=new StringBuilder(100);
            GetClassName(dialog,label,100); if (label.ToString()!="#32770") return true;
            GetWindowText(dialog,label,100);
            if (!label.ToString().StartsWith(phase,StringComparison.OrdinalIgnoreCase)) return true;
            IntPtr edit=IntPtr.Zero, button=IntPtr.Zero;
            EnumChildWindows(dialog,delegate(IntPtr child,IntPtr unused) {
                GetClassName(child,label,100);
                if (label.ToString()=="Button" && GetDlgCtrlID(child)==1) button=child;
                if (label.ToString()=="Edit" && IsWindowVisible(child)) {
                    for (var h=child; h!=dialog && h!=IntPtr.Zero; h=GetParent(h)) {
                        int id=GetDlgCtrlID(h);
                        if (id==1148 || id==1152 || id==1001) {edit=child;break;}
                    }
                }
                return true;
            },IntPtr.Zero);
            if (edit==IntPtr.Zero || button==IntPtr.Zero) return true;
            SendMessage(edit,0x000C,IntPtr.Zero,path); // WM_SETTEXT
            PostMessage(dialog,0x0111,new IntPtr(1),button); // WM_COMMAND / IDOK
            selected=dialog;
            return false;
        },IntPtr.Zero);
        return selected;
    }
}
"@
    $expected = Join-Path $project 'build\windows\x64\runner\Debug\desktop_storage.exe'
    $previous = [IntPtr]::Zero
    foreach ($phase in 'Save','Open','Open') {
        $deadline = (Get-Date).AddMinutes(4)
        $submitted = [IntPtr]::Zero
        while ((Get-Date) -lt $deadline -and $submitted -eq [IntPtr]::Zero) {
            $process = Get-Process desktop_storage -ErrorAction SilentlyContinue | Where-Object Path -eq $expected | Select-Object -First 1
            if ($process) { $submitted = [FixtureChooser]::Submit($process.Id,$phase,$export,$previous) }
            if ($submitted -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 150 }
        }
        if ($submitted -eq [IntPtr]::Zero) { throw "The test app's native $phase dialog was unavailable" }
        $previous = $submitted
        Write-Output "Submitted $phase dialog"
    }
}
try {
    if (!$env:PUB_CACHE) { $env:PUB_CACHE = Join-Path $originalLocal 'Pub\Cache' }
    $env:LOCALAPPDATA = Join-Path $fixture 'AppData'
    [void][IO.Directory]::CreateDirectory($env:LOCALAPPDATA)
    & $flutter test --no-pub --reporter expanded -d windows --dart-define=TEST_ISOLATED_MODEL_STORE=true "--dart-define=TEST_MODEL_CONFIG_DIRECTORY=$fixture" integration_test/model_config_test.dart
    if ($LASTEXITCODE) { throw 'Flutter model configuration journey failed' }
    $finished = Wait-Job $driver -Timeout 10
    if (!$finished -or $driver.State -ne 'Completed') { throw 'Native panel verification failed' }
    Receive-Job $driver
} finally {
    Stop-Job $driver
    Remove-Job $driver
    $env:LOCALAPPDATA = $originalLocal
    $env:PUB_CACHE = $originalCache
    [IO.Directory]::Delete($fixture, $true)
}
