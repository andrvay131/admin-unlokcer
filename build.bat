@echo off
setlocal
set "ADMIN_UNLOCKER_BUILD_BAT=%~f0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $bat=$env:ADMIN_UNLOCKER_BUILD_BAT; $text=[IO.File]::ReadAllText($bat); $mark='# POWERSHELL_PAYLOAD'; $pos=$text.LastIndexOf($mark); if($pos -lt 0){ Write-Host 'BUILD FAILED'; Write-Host 'Reason: PowerShell payload marker not found.'; exit 1 }; $script=$text.Substring($pos + $mark.Length); Invoke-Expression $script"
exit /b %ERRORLEVEL%

# POWERSHELL_PAYLOAD
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message)
    $script:LogLines.Add($Message) | Out-Null
    Add-Content -LiteralPath $script:LogPath -Value $Message -Encoding UTF8
}

function Write-ConsoleAndLog {
    param([string]$Message)
    Write-Host $Message
    Write-Log $Message
}

function Fail-Build {
    param([string]$Reason, [int]$ExitCode = 1)
    if ($script:EmbeddedHeaderPath -and (Test-Path -LiteralPath $script:EmbeddedHeaderPath)) {
        Remove-Item -LiteralPath $script:EmbeddedHeaderPath -Force -ErrorAction SilentlyContinue
    }
    Write-Log ''
    Write-ConsoleAndLog 'BUILD FAILED'
    Write-ConsoleAndLog ("Reason: {0}" -f $Reason)
    exit $ExitCode
}

function Quote-Arg {
    param([string]$Value)
    if ($Value -match '[\s"]') {
        return '"' + ($Value -replace '"', '\"') + '"'
    }
    return $Value
}

function Add-Unique {
    param(
        [System.Collections.Generic.List[string]]$List,
        [string]$Value
    )
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    foreach ($item in $List) {
        if ($item.Equals($Value, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    $List.Add($Value) | Out-Null
    return $true
}

function Find-VsWhere {
    $candidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft Visual Studio\Installer\vswhere.exe')
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    $cmd = Get-Command vswhere.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-SupportedVisualStudioYears {
    return @('2022', '2019', '2017')
}

function Test-IsElevated {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Find-VisualStudioInstall {
    if ($env:VSINSTALLDIR -and (Test-Path -LiteralPath $env:VSINSTALLDIR)) {
        if ($env:VSINSTALLDIR -match '\\(2017|2019|2022)\\') {
            Write-Log ("Using supported VSINSTALLDIR from environment: {0}" -f $env:VSINSTALLDIR)
            return $env:VSINSTALLDIR
        }
        Write-Log ("Ignoring unsupported VSINSTALLDIR from environment: {0}" -f $env:VSINSTALLDIR)
    }

    $vswhere = Find-VsWhere
    if ($vswhere) {
        Write-Log ("Found vswhere: {0}" -f $vswhere)
        $result = & $vswhere -latest -version '[15.0,18.0)' -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>&1
        foreach ($line in $result) { Write-Log ("vswhere: {0}" -f $line) }
        $path = ($result | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
        if ($path) { return $path }

        $anyResult = & $vswhere -latest -version '[15.0,18.0)' -products * -property installationPath 2>&1
        foreach ($line in $anyResult) { Write-Log ("vswhere-any: {0}" -f $line) }
        $anyPath = ($anyResult | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
        if ($anyPath) {
            Write-Log 'Visual Studio is installed, but vswhere did not report the MSVC C++ tools component.'
            return $anyPath
        }
    } else {
        Write-Log 'vswhere.exe was not found; probing common Visual Studio locations.'
    }

    $years = Get-SupportedVisualStudioYears
    $editions = @('BuildTools', 'Community', 'Professional', 'Enterprise')
    $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ }
    foreach ($root in $roots) {
        foreach ($year in $years) {
            foreach ($edition in $editions) {
                $candidate = Join-Path $root ("Microsoft Visual Studio\{0}\{1}" -f $year, $edition)
                if (Test-Path -LiteralPath (Join-Path $candidate 'VC\Auxiliary\Build\vcvars64.bat')) {
                    return $candidate
                }
            }
        }
    }
    return $null
}

function Find-VcVars {
    param([string]$InstallPath)
    $candidates = @()
    if ($env:VCINSTALLDIR) {
        if ($env:VCINSTALLDIR -match '\\(2017|2019|2022)\\') {
            $candidates += Join-Path $env:VCINSTALLDIR 'Auxiliary\Build\vcvars64.bat'
            $candidates += Join-Path $env:VCINSTALLDIR 'Auxiliary\Build\vcvarsall.bat'
        }
    }
    if ($env:VSINSTALLDIR -and ($env:VSINSTALLDIR -match '\\(2017|2019|2022)\\')) {
        $candidates += Join-Path $env:VSINSTALLDIR 'Common7\Tools\VsDevCmd.bat'
    }
    if ($InstallPath) {
        $candidates += Join-Path $InstallPath 'VC\Auxiliary\Build\vcvars64.bat'
        $candidates += Join-Path $InstallPath 'VC\Auxiliary\Build\vcvarsall.bat'
        $candidates += Join-Path $InstallPath 'Common7\Tools\VsDevCmd.bat'
    }
    $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ }
    foreach ($root in $roots) {
        foreach ($year in Get-SupportedVisualStudioYears) {
            $base = Join-Path $root ("Microsoft Visual Studio\{0}" -f $year)
            if (Test-Path -LiteralPath $base) {
                $candidates += Get-ChildItem -LiteralPath $base -Recurse -Filter vcvars64.bat -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty FullName
                $candidates += Get-ChildItem -LiteralPath $base -Recurse -Filter VsDevCmd.bat -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty FullName
            }
        }
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

function Test-SupportedVsEnvironment {
    if ($env:VisualStudioVersion -and $env:VisualStudioVersion -match '^(15|16|17)\.') { return $true }
    if ($env:VSINSTALLDIR -and $env:VSINSTALLDIR -match '\\(2017|2019|2022)\\') { return $true }
    if ($env:VCINSTALLDIR -and $env:VCINSTALLDIR -match '\\(2017|2019|2022)\\') { return $true }
    return $false
}

function Invoke-VsInstallerCommand {
    param(
        [string]$FilePath,
        [string]$Arguments
    )
    Write-Log ("Running Visual Studio installer: {0} {1}" -f $FilePath, $Arguments)
    if (Test-IsElevated) {
        $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -WindowStyle Hidden -Wait -PassThru
    } else {
        Write-Log 'Installer requires elevation; requesting Windows elevation.'
        $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -Verb RunAs -Wait -PassThru
    }
    Write-Log ("Visual Studio installer exit code: {0}" -f $process.ExitCode)
    return ($process.ExitCode -eq 0 -or $process.ExitCode -eq 3010)
}

function Install-MsvcBuildComponents {
    param([string]$InstallPath)
    $components = '--add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.Windows10SDK.19041 --includeRecommended --quiet --norestart'
    if ($InstallPath -and (Test-Path -LiteralPath $InstallPath)) {
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        if (-not (Test-Path -LiteralPath $setup)) { $setup = Join-Path $env:ProgramFiles 'Microsoft Visual Studio\Installer\setup.exe' }
        if (-not (Test-Path -LiteralPath $setup)) {
            Write-Log 'Visual Studio setup.exe was not found for modifying the existing installation.'
            return $false
        }
        $args = ('modify --installPath "{0}" {1}' -f $InstallPath, $components)
        return Invoke-VsInstallerCommand $setup $args
    }

    $bootstrapper = Join-Path $env:TEMP 'vs_BuildTools.exe'
    Write-Log ("No Visual Studio installation was found; downloading Build Tools bootstrapper to {0}" -f $bootstrapper)
    try {
        Invoke-WebRequest -Uri 'https://aka.ms/vs/17/release/vs_BuildTools.exe' -OutFile $bootstrapper -UseBasicParsing
    } catch {
        Write-Log ("Build Tools download failed: {0}" -f $_.Exception.Message)
        return $false
    }
    if (-not (Test-Path -LiteralPath $bootstrapper)) { return $false }
    $args = 'modify --installPath "{0}" {1}' -f (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\BuildTools'), $components
    $ok = Invoke-VsInstallerCommand $bootstrapper $args
    if (-not $ok) {
        $args = 'install --productId Microsoft.VisualStudio.Product.BuildTools --channelId VisualStudio.17.Release --installPath "{0}" {1}' -f (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\BuildTools'), $components
        $ok = Invoke-VsInstallerCommand $bootstrapper $args
    }
    return $ok
}

function Import-VcEnvironment {
    param([string]$VcVars)
    Write-Log ("Configuring MSVC environment with: {0}" -f $VcVars)
    $fileName = [IO.Path]::GetFileName($VcVars)
    $arg = if ($fileName.Equals('vcvarsall.bat', [StringComparison]::OrdinalIgnoreCase)) {
        ' amd64'
    } elseif ($fileName.Equals('VsDevCmd.bat', [StringComparison]::OrdinalIgnoreCase)) {
        ' -arch=x64 -host_arch=x64'
    } else {
        ''
    }
    $cmd = ('call "{0}"{1} >nul && set' -f $VcVars, $arg)
    $envLines = & cmd.exe /d /c $cmd 2>&1
    if ($LASTEXITCODE -ne 0) {
        foreach ($line in $envLines) { Write-Log ("vcvars: {0}" -f $line) }
        Fail-Build 'vcvars failed to configure the MSVC environment.'
    }
    foreach ($line in $envLines) {
        $idx = $line.IndexOf('=')
        if ($idx -gt 0) {
            $name = $line.Substring(0, $idx)
            $value = $line.Substring($idx + 1)
            [Environment]::SetEnvironmentVariable($name, $value, 'Process')
        }
    }
}

function Invoke-LoggedCommand {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$Label
    )
    Write-Log ''
    Write-Log ("[{0}]" -f $Label)
    Write-Log ((Quote-Arg $FilePath) + ' ' + (($Arguments | ForEach-Object { Quote-Arg $_ }) -join ' '))
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $FilePath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    foreach ($line in $output) { Write-Log ([string]$line) }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = (($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine)
    }
}

function Parse-ClResponse {
    param([string]$Path)
    $items = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-Path -LiteralPath $Path)) { return $items }
    foreach ($raw in Get-Content -LiteralPath $Path) {
        $line = $raw.Trim()
        if (-not $line) { continue }
        if ($line.StartsWith('#')) { continue }
        if ($line.StartsWith('"') -and $line.EndsWith('"')) {
            $line = $line.Substring(1, $line.Length - 2)
        }
        $items.Add($line) | Out-Null
    }
    return $items
}

function Get-DiscoveredFiles {
    param([string]$Root)
    $excludedDirs = @('\.git\', '\build\', '\.vs\', '\AdminUnlocker.exe.WebView2\', '\admins unlockr.exe.WebView2\', '\vortex.exe.WebView2\')
    $files = Get-ChildItem -LiteralPath $Root -Recurse -File -Include *.cpp,*.h,*.rc -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($Root.Length).TrimStart('\')
            foreach ($dir in $excludedDirs) {
                if (('\{0}' -f $rel) -like "*$dir*") { return $false }
            }
            return $true
        }
    return $files
}

function Write-ResponseFile {
    param(
        [string]$Path,
        [System.Collections.Generic.List[string]]$Items
    )
    $content = $Items | ForEach-Object {
        if ($_ -match '^/(Fo|Fe)(.+)$') {
            $prefix = '/' + $Matches[1]
            $value = $Matches[2] -replace '"', '\"'
            $prefix + '"' + $value + '"'
        } elseif ($_ -match '^[A-Za-z0-9_./:\\=+-]+$') {
            $_
        } else {
            '"' + ($_ -replace '"', '\"') + '"'
        }
    }
    Set-Content -LiteralPath $Path -Value $content -Encoding UTF8
}

function Add-MissingLibrariesFromOutput {
    param(
        [string]$Output,
        [System.Collections.Generic.List[string]]$Libraries
    )
    $before = $Libraries.Count
    $checks = @(
        @{ Pattern = 'Dwm[A-Za-z0-9_]*|dwmapi'; Lib = 'dwmapi.lib' },
        @{ Pattern = 'Path[A-Za-z0-9_]*W|Path[A-Za-z0-9_]*A|Shlwapi|StrStrI|AssocQueryString'; Lib = 'shlwapi.lib' },
        @{ Pattern = 'SetWindowTheme|OpenThemeData|CloseThemeData|DrawTheme'; Lib = 'uxtheme.lib' },
        @{ Pattern = 'TaskScheduler|ITask|IRegisteredTask|CLSID_TaskScheduler'; Lib = 'taskschd.lib' },
        @{ Pattern = 'NetUser|NetLocalGroup|NetApiBuffer'; Lib = 'netapi32.lib' },
        @{ Pattern = 'GetAdaptersAddresses|GetIfEntry|IpHelper'; Lib = 'iphlpapi.lib' },
        @{ Pattern = 'WinVerifyTrust|CryptCAT|Cert[A-Za-z0-9_]*'; Lib = 'wintrust.lib' },
        @{ Pattern = 'Crypt[A-Za-z0-9_]*'; Lib = 'crypt32.lib' },
        @{ Pattern = 'PlaySound|waveOut|mciSendString'; Lib = 'winmm.lib' },
        @{ Pattern = 'EnumProcesses|GetProcessMemoryInfo|Psapi'; Lib = 'psapi.lib' },
        @{ Pattern = 'InitCommonControls|ImageList_|PropertySheet'; Lib = 'comctl32.lib' },
        @{ Pattern = 'CoCreateInstance|CoInitialize|CLSID_|IID_'; Lib = 'ole32.lib' },
        @{ Pattern = 'SysAllocString|Variant[A-Za-z0-9_]*'; Lib = 'oleaut32.lib' },
        @{ Pattern = 'ShellExecute|CommandLineToArgv|SHGet|SHFileOperation'; Lib = 'shell32.lib' },
        @{ Pattern = 'Reg[A-Za-z0-9_]*|AdjustTokenPrivileges|OpenProcessToken|LookupPrivilegeValue'; Lib = 'advapi32.lib' },
        @{ Pattern = 'WSAStartup|socket|connect|send|recv|closesocket'; Lib = 'ws2_32.lib' },
        @{ Pattern = 'WinHttp[A-Za-z0-9_]*'; Lib = 'winhttp.lib' },
        @{ Pattern = 'GetFileVersionInfo|VerQueryValue'; Lib = 'version.lib' },
        @{ Pattern = 'SetupDi[A-Za-z0-9_]*'; Lib = 'setupapi.lib' },
        @{ Pattern = 'WTS[A-Za-z0-9_]*'; Lib = 'wtsapi32.lib' },
        @{ Pattern = 'Bcrypt[A-Za-z0-9_]*|BCrypt[A-Za-z0-9_]*'; Lib = 'bcrypt.lib' }
    )
    foreach ($check in $checks) {
        if ($Output -match $check.Pattern) {
            if (Add-Unique $Libraries $check.Lib) {
                $script:FixesApplied.Add(("Added linker dependency {0} after unresolved symbol match '{1}'." -f $check.Lib, $check.Pattern)) | Out-Null
            }
        }
    }
    return ($Libraries.Count -gt $before)
}

function Add-CommonBuildFixesFromOutput {
    param(
        [string]$Output,
        [System.Collections.Generic.List[string]]$CompileFlags
    )
    $changed = $false
    if ($Output -match 'C1128|C1060|C1076') {
        if (Add-Unique $CompileFlags '/bigobj') {
            $script:FixesApplied.Add('Added /bigobj for large generated object sections.') | Out-Null
            $changed = $true
        }
        if (Add-Unique $CompileFlags '/Zm300') {
            $script:FixesApplied.Add('Added /Zm300 after compiler memory/heap diagnostic.') | Out-Null
            $changed = $true
        }
    }
    if ($Output -match 'C4819|C4566|illegal byte sequence|source file is not valid UTF-8') {
        if (Add-Unique $CompileFlags '/utf-8') {
            $script:FixesApplied.Add('Added /utf-8 after source encoding diagnostic.') | Out-Null
            $changed = $true
        }
    }
    if ($Output -match 'unresolved external symbol _WinMain|unresolved external symbol WinMain') {
        if (Add-Unique $CompileFlags '/DUNICODE') { $changed = $true }
        if (Add-Unique $CompileFlags '/D_UNICODE') { $changed = $true }
        if ($changed) { $script:FixesApplied.Add('Added Unicode defines after WinMain linkage diagnostic.') | Out-Null }
    }
    return $changed
}

$script:Root = Split-Path -Parent $env:ADMIN_UNLOCKER_BUILD_BAT
Set-Location -LiteralPath $script:Root
$script:LogPath = Join-Path $script:Root 'build.log'
$script:LogLines = [System.Collections.Generic.List[string]]::new()
$script:FixesApplied = [System.Collections.Generic.List[string]]::new()
$script:EmbeddedHeaderPath = $null
Set-Content -LiteralPath $script:LogPath -Value @(
    'Admin Unlocker smart build log',
    ('Started: {0:yyyy-MM-dd HH:mm:ss}' -f (Get-Date)),
    ('Root: {0}' -f $script:Root),
    ''
) -Encoding UTF8

try {
    $buildDir = Join-Path $script:Root 'build'
    if (-not (Test-Path -LiteralPath $buildDir)) {
        New-Item -ItemType Directory -Path $buildDir | Out-Null
        Write-Log ("Created build directory: {0}" -f $buildDir)
    }

    # API credentials are entered in the app and DPAPI-protected for the current user.
    # Never prompt for or embed secrets in a distributable executable.
    $script:EmbeddedHeaderPath = $null

    $autoProject = Join-Path $script:Root 'AdminUnlockerAuto\AdminUnlockerAuto.csproj'
    $dotnet = (Get-Command dotnet.exe -ErrorAction SilentlyContinue).Source
    if (-not $dotnet) { Fail-Build 'dotnet SDK is required to bundle Admin Unlocker Auto.' }
    if (-not (Test-Path -LiteralPath $autoProject)) { Fail-Build ("Admin Unlocker Auto sources were not found: {0}" -f $autoProject) }
    $autoBundleDir = Join-Path $buildDir 'AdminUnlockerAutoBundle'
    New-Item -ItemType Directory -Path $autoBundleDir -Force | Out-Null
    $autoPublish = Invoke-LoggedCommand $dotnet @(
        'publish', $autoProject, '-c', 'Release', '-r', 'win-x64', '--self-contained', 'true',
        '-p:PublishSingleFile=true', '-p:IncludeNativeLibrariesForSelfExtract=true',
        '-p:DebugType=None', '-p:DebugSymbols=false', '-o', $autoBundleDir
    ) 'publish bundled Admin Unlocker Auto scanner'
    if ($autoPublish.ExitCode -ne 0) { Fail-Build 'Bundled Admin Unlocker Auto publish failed. See build.log.' }
    $autoBundleExe = Join-Path $autoBundleDir 'AdminUnlockerAuto.exe'
    if (-not (Test-Path -LiteralPath $autoBundleExe)) { Fail-Build 'Bundled Admin Unlocker Auto executable was not generated.' }
    Write-Log ("Bundled Admin Unlocker Auto size: {0} bytes" -f (Get-Item -LiteralPath $autoBundleExe).Length)

    $buildMsvc = Get-ChildItem -LiteralPath $script:Root -Recurse -File -Filter build_msvc.bat -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notlike '*\.WebView2\*' } |
        Select-Object -First 1
    if ($buildMsvc) {
        Write-Log ("Found build_msvc.bat: {0}" -f $buildMsvc.FullName)
    } else {
        Write-Log 'build_msvc.bat was not found; continuing with smart build rules.'
    }

    $discovered = @(Get-DiscoveredFiles $script:Root)
    $cppFiles = @($discovered | Where-Object { $_.Extension.Equals('.cpp', [StringComparison]::OrdinalIgnoreCase) } | Sort-Object FullName)
    $headerFiles = @($discovered | Where-Object { $_.Extension.Equals('.h', [StringComparison]::OrdinalIgnoreCase) } | Sort-Object FullName)
    $rcFiles = @($discovered | Where-Object { $_.Extension.Equals('.rc', [StringComparison]::OrdinalIgnoreCase) } | Sort-Object FullName)
    $mainCpp = $cppFiles | Where-Object { $_.Name.Equals('main.cpp', [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1

    Write-Log ("Discovered C++ sources: {0}" -f $cppFiles.Count)
    foreach ($file in $cppFiles) { Write-Log ("  cpp: {0}" -f $file.FullName) }
    Write-Log ("Discovered headers: {0}" -f $headerFiles.Count)
    foreach ($file in $headerFiles) { Write-Log ("  h: {0}" -f $file.FullName) }
    Write-Log ("Discovered resources: {0}" -f $rcFiles.Count)
    foreach ($file in $rcFiles) { Write-Log ("  rc: {0}" -f $file.FullName) }

    if (-not $mainCpp) { Fail-Build 'main.cpp was not found in the current project directory.' }
    if ($cppFiles.Count -eq 0) { Fail-Build 'No .cpp files were found.' }

    $installPath = Find-VisualStudioInstall
    $vcvars = Find-VcVars $installPath
    if (-not $vcvars) {
        Write-Log 'MSVC environment was not found; attempting to install missing C++ build components.'
        if (Install-MsvcBuildComponents $installPath) {
            $installPath = Find-VisualStudioInstall
            $vcvars = Find-VcVars $installPath
        }
    }
    if (-not $vcvars) {
        $existingCl = (Get-Command cl.exe -ErrorAction SilentlyContinue).Source
        if ($existingCl -and (Test-SupportedVsEnvironment)) {
            Write-Log ("vcvars was not found, but supported MSVC cl.exe is already available in the current environment: {0}" -f $existingCl)
        } elseif ($existingCl) {
            Write-Log ("Ignoring cl.exe because the current environment is not VS2017/2019/2022: {0}" -f $existingCl)
            Fail-Build 'Visual Studio 2017/2019/2022 C++ build tools/vcvars were not found.'
        } elseif ($installPath) {
            Fail-Build ("Visual Studio was found at {0}, but MSVC C++ build tools/vcvars*.bat were not found after component installation." -f $installPath)
        } else {
            Fail-Build 'Visual Studio 2017/2019/2022 C++ build tools/vcvars were not found.'
        }
    }
    Write-Log ("Visual Studio install: {0}" -f ($(if ($installPath) { $installPath } else { '<unknown>' })))
    if ($vcvars) { Import-VcEnvironment $vcvars }

    $cl = (Get-Command cl.exe -ErrorAction SilentlyContinue).Source
    $rc = (Get-Command rc.exe -ErrorAction SilentlyContinue).Source
    $msbuild = (Get-Command MSBuild.exe -ErrorAction SilentlyContinue).Source
    if (-not $cl) { Fail-Build 'cl.exe was not found after vcvars configuration.' }
    if (-not $rc) { Fail-Build 'rc.exe was not found after vcvars configuration.' }
    Write-Log ("cl.exe: {0}" -f $cl)
    Write-Log ("rc.exe: {0}" -f $rc)
    if ($msbuild) { Write-Log ("MSBuild.exe: {0}" -f $msbuild) }
    else { Write-Log 'MSBuild.exe was not found in the imported environment; continuing with direct cl.exe build.' }

    $compileFlags = [System.Collections.Generic.List[string]]::new()
    $libraries = [System.Collections.Generic.List[string]]::new()
    $rspItems = Parse-ClResponse (Join-Path $script:Root 'cl.rsp')
    foreach ($item in $rspItems) {
        if ($item -match '\.(cpp|cxx|cc)$') { continue }
        if ($item -match '\.lib$') { [void](Add-Unique $libraries $item); continue }
        [void](Add-Unique $compileFlags $item)
    }
    foreach ($flag in @('/nologo', '/EHsc', '/std:c++17', '/utf-8', '/bigobj', '/Zm300', '/DUNICODE', '/D_UNICODE')) {
        [void](Add-Unique $compileFlags $flag)
    }
    foreach ($lib in @(
        'user32.lib', 'gdi32.lib', 'shell32.lib', 'advapi32.lib', 'comctl32.lib',
        'ole32.lib', 'oleaut32.lib', 'uxtheme.lib', 'dwmapi.lib', 'shlwapi.lib',
        'taskschd.lib', 'comsuppw.lib', 'winmm.lib', 'psapi.lib', 'netapi32.lib',
        'iphlpapi.lib', 'wintrust.lib', 'crypt32.lib', 'version.lib', 'comdlg32.lib',
        'ws2_32.lib', 'winhttp.lib'
    )) {
        [void](Add-Unique $libraries $lib)
    }

    $resFiles = [System.Collections.Generic.List[string]]::new()
    foreach ($rcFile in $rcFiles) {
        $baseName = ($rcFile.FullName.Substring($script:Root.Length).TrimStart('\') -replace '[\\/:*?"<>| ]+', '_')
        $resPath = Join-Path $buildDir ([IO.Path]::ChangeExtension($baseName, '.res'))
        $rcResult = Invoke-LoggedCommand $rc @('/nologo', '/fo', $resPath, $rcFile.FullName) ("resource: {0}" -f $rcFile.Name)
        if ($rcResult.ExitCode -ne 0) {
            Fail-Build ("Resource compilation failed for {0}. See build.log." -f $rcFile.Name)
        }
        $resFiles.Add($resPath) | Out-Null
    }

    $exePath = Join-Path $script:Root 'AdminUnlocker.exe'
    $maxAttempts = 6
    $lastOutput = ''
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        Write-Log ''
        Write-Log ("Build attempt {0} of {1}" -f $attempt, $maxAttempts)
        $responsePath = Join-Path $buildDir 'smart_cl.rsp'
        $argsForResponse = [System.Collections.Generic.List[string]]::new()
        foreach ($flag in $compileFlags) { $argsForResponse.Add($flag) | Out-Null }
        $argsForResponse.Add(('/Fo{0}\\' -f $buildDir.TrimEnd('\'))) | Out-Null
        $argsForResponse.Add(('/Fe{0}' -f $exePath)) | Out-Null
        foreach ($src in $cppFiles) { $argsForResponse.Add($src.FullName) | Out-Null }
        foreach ($res in $resFiles) { $argsForResponse.Add($res) | Out-Null }
        foreach ($lib in $libraries) { $argsForResponse.Add($lib) | Out-Null }
        Write-ResponseFile $responsePath $argsForResponse

        $result = Invoke-LoggedCommand $cl @("@$responsePath") 'compile and link'
        $lastOutput = $result.Output
        if ($result.ExitCode -eq 0) { break }

        $changed = $false
        if ($lastOutput -match 'LNK2019|LNK2001|unresolved external symbol') {
            if (Add-MissingLibrariesFromOutput $lastOutput $libraries) { $changed = $true }
        }
        if (Add-CommonBuildFixesFromOutput $lastOutput $compileFlags) { $changed = $true }

        if ($changed) {
            Write-Log 'Automatic fixes applied before retry:'
            foreach ($fix in $script:FixesApplied) { Write-Log ("  fix: {0}" -f $fix) }
            continue
        }

        if ($lastOutput -match 'fatal error C1083: Cannot open include file: ''([^'']+)''') {
            Fail-Build ("Missing include file: {0}" -f $Matches[1])
        }
        if ($lastOutput -match 'LNK2005|already defined in') {
            Fail-Build 'Duplicate definition linker error. See build.log for symbols.'
        }
        if ($lastOutput -match 'LNK1104: cannot open file ''([^'']+)''') {
            Fail-Build ("Linker could not open required file: {0}" -f $Matches[1])
        }
        Fail-Build 'Compilation failed and no safe automatic fix matched. See build.log.'
    }

    if (-not (Test-Path -LiteralPath $exePath)) { Fail-Build 'AdminUnlocker.exe was not generated.' }
    $exeItem = Get-Item -LiteralPath $exePath
    if ($exeItem.Length -le 0) { Fail-Build 'AdminUnlocker.exe was generated with zero size.' }
    Write-Log ("EXE: {0}" -f $exePath)
    Write-Log ("EXE size: {0} bytes" -f $exeItem.Length)

    Write-Log ''
    Write-Log '[startup test]'
    $process = Start-Process -FilePath $exePath -ArgumentList '--build-self-test' -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(10000)) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        Fail-Build 'Startup self-test timed out.'
    }
    Write-Log ("Startup self-test exit code: {0}" -f $process.ExitCode)
    if ($process.ExitCode -ne 0) { Fail-Build ("Startup self-test failed with exit code {0}." -f $process.ExitCode) }

    Write-Log ''
    Write-Log '[embedded Admin Unlocker Auto smoke test]'
    $autoTest = Start-Process -FilePath $exePath -ArgumentList '--bundle-self-test' -WindowStyle Hidden -PassThru
    if (-not $autoTest.WaitForExit(30000)) {
        Stop-Process -Id $autoTest.Id -Force -ErrorAction SilentlyContinue
        Fail-Build 'Embedded scanner smoke test timed out.'
    }
    Write-Log ("Embedded scanner smoke-test exit code: {0}" -f $autoTest.ExitCode)
    if ($autoTest.ExitCode -ne 0) { Fail-Build ("Embedded scanner smoke test failed with exit code {0}." -f $autoTest.ExitCode) }

    Write-Log ''
    Write-Log 'Fixes applied:'
    if ($script:FixesApplied.Count -eq 0) {
        Write-Log '  none'
    } else {
        foreach ($fix in $script:FixesApplied) { Write-Log ("  {0}" -f $fix) }
    }
    if ($script:EmbeddedHeaderPath -and (Test-Path -LiteralPath $script:EmbeddedHeaderPath)) {
        Remove-Item -LiteralPath $script:EmbeddedHeaderPath -Force
    }
    Write-ConsoleAndLog 'BUILD SUCCESS'
    exit 0
}
catch {
    if ($script:EmbeddedHeaderPath -and (Test-Path -LiteralPath $script:EmbeddedHeaderPath)) {
        Remove-Item -LiteralPath $script:EmbeddedHeaderPath -Force -ErrorAction SilentlyContinue
    }
    Write-Log ("Unhandled build script error: {0}" -f $_.Exception.Message)
    Write-ConsoleAndLog 'BUILD FAILED'
    Write-ConsoleAndLog ("Reason: {0}" -f $_.Exception.Message)
    exit 1
}

