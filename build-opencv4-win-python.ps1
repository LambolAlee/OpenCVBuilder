<#
.SYNOPSIS
Build a trimmed OpenCV (core + imgproc + imgcodecs) with Python 3 bindings on Windows.

.DESCRIPTION
Run this script from inside an OpenCV source checkout (the same way
build-opencv4-win.ps1 is used). It reuses opencv4_cmake_options_py.txt and
additionally drives the Python 3 bindings, then runs `cmake --target install`.

The resulting python module is a CPython-specific extension (not abi3),
linked against a static CRT (/MT) so it does not need the VC++ redistributable.

Examples:
  .\build-opencv4-win-python.ps1 -VsArch x86 -VsVer v142 -VsCRT mt

.PARAMETER VsArch
x86 (default, Win32) or x64.

.PARAMETER VsVer
MSVC toolset: v140 (VS2015), v141 (VS2017), v142 (VS2019), v143 (VS2022).

.PARAMETER VsCRT
mt (static CRT, default, no redist needed) or md (dynamic CRT).

.PARAMETER BuildType
Release (default) or MinSizeRel / RelWithDebInfo.

.PARAMETER PythonExe
Full path to the target python.exe. When omitted, pythonLocation
(set by actions/setup-python) or `python` from PATH is used.

.PARAMETER OptionsFile
CMake options file, defaults to opencv4_cmake_options_py.txt.
#>

param (
    [Parameter(Mandatory = $false)]
    [ValidateSet('x86', 'x64')]
    [string] $VsArch = 'x86',

    [Parameter(Mandatory = $false)]
    [ValidateSet('v140', 'v141', 'v142', 'v143')]
    [string] $VsVer = 'v142',

    [Parameter(Mandatory = $false)]
    [ValidateSet('mt', 'md')]
    [string] $VsCRT = 'mt',

    [Parameter(Mandatory = $false)]
    [ValidateSet('Release', 'MinSizeRel', 'RelWithDebInfo')]
    [string] $BuildType = 'Release',

    [Parameter(Mandatory = $false)]
    [string] $PythonExe = '',

    [Parameter(Mandatory = $false)]
    [string] $OptionsFile = 'opencv4_cmake_options_py.txt'
)

$ErrorActionPreference = 'Stop'
Set-PSDebug -Trace 0

function Fail([string] $Message)
{
    Write-Host "ERROR: $Message" -ForegroundColor Red
    exit 1
}

function Show-CMakeErrorLog([string] $BuildDir)
{
    $log = Join-Path $BuildDir 'CMakeFiles/CMakeError.log'
    if (Test-Path $log)
    {
        Write-Host "----- CMakeFiles/CMakeError.log (tail) -----" -ForegroundColor Yellow
        Get-Content $log -Tail 60
        Write-Host "----- end of CMakeError.log -----" -ForegroundColor Yellow
    }
    $out = Join-Path $BuildDir 'CMakeFiles/CMakeOutput.log'
    if (Test-Path $out)
    {
        Write-Host "----- CMakeFiles/CMakeOutput.log (python/numpy related lines) -----" -ForegroundColor Yellow
        Select-String -Path $out -Pattern 'python|numpy|Python' -CaseSensitive:$false | Select-Object -Last 40 |
            ForEach-Object { $_.Line }
        Write-Host "----- end of CMakeOutput.log -----" -ForegroundColor Yellow
    }
}

Write-Host "Params: VsArch=$VsArch VsVer=$VsVer VsCRT=$VsCRT BuildType=$BuildType PythonExe=$PythonExe"

if (-not (Get-Command cmake -ErrorAction SilentlyContinue))
{
    Fail 'cmake not found on PATH. On GitHub Actions windows runners it is preinstalled; locally run inside "x86/x64 Native Tools Command Prompt for VS".'
}

switch ($VsArch)
{
    x64 { $ArchFlag = 'x64' }
    x86 { $ArchFlag = 'Win32' }
    default { Fail "unsupported arch $VsArch" }
}

# ---------------------------------------------------------------- locate python
if (-not $PythonExe)
{
    if ($env:pythonLocation)
    {
        $PythonExe = Join-Path $env:pythonLocation 'python.exe'
    }
    elseif (Get-Command python -ErrorAction SilentlyContinue)
    {
        $PythonExe = (Get-Command python).Source
    }
    else
    {
        Fail 'python.exe not found. Pass -PythonExe <path> or set pythonLocation.'
    }
}

if (-not (Test-Path $PythonExe))
{
    Fail "PythonExe not found: $PythonExe"
}
$PythonExe = (Resolve-Path $PythonExe).Path
$PyPrefix = Split-Path -Parent $PythonExe
$PyInclude = Join-Path $PyPrefix 'include'
$PyLibDir = Join-Path $PyPrefix 'libs'

$PyMajorMinor = (& $PythonExe -c "import sys; print('%d.%d' % sys.version_info[:2])").Trim()
$PyBits = (& $PythonExe -c "import struct; print(struct.calcsize('P') * 8)").Trim()
$PyAbiTag = (& $PythonExe -c "import sys; print('cp%d%d' % sys.version_info[:2])").Trim()
Write-Host "Python: $PythonExe ($PyMajorMinor, $PyBits bit, $PyAbiTag)"

if ($PyBits -ne '32')
{
    Fail "expected a 32-bit Python for -VsArch x86, got $PyBits bit."
}
if (-not (Test-Path (Join-Path $PyInclude 'Python.h')))
{
    Fail "Python headers not found: $PyInclude\Python.h"
}

$PyLibName = 'python' + ($PyMajorMinor -replace '\.', '') + '.lib'
$PyLib = Get-ChildItem -Path $PyLibDir -Filter $PyLibName -File -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $PyLib)
{
    Fail "Python import library not found: $PyLibDir\$PyLibName"
}
$PyLib = $PyLib.FullName

$NumpyInclude = (& $PythonExe -c "import numpy; print(numpy.get_include())").Trim()
$NumpyVersion = (& $PythonExe -c "import numpy; print(numpy.__version__)").Trim()
if (-not (Test-Path (Join-Path $NumpyInclude 'numpy/arrayobject.h')))
{
    Fail "numpy headers not found (PYTHON3_NUMPY_INCLUDE_DIRS=$NumpyInclude). Run: pip install numpy"
}
Write-Host "numpy: $NumpyVersion ($NumpyInclude)"

# ---------------------------------------------------------------- cmake options
# CMake parses backslashes in most cache values as escapes: a library path such as
# C:\hostedtoolcache\...\python38.lib ends up as "Invalid character escape '\h'" in
# target_link_libraries. Always hand CMake forward-slash paths.
function ConvertTo-CMakePath
{
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $null }
    return $Path.Replace('\', '/')
}

$Root = (Get-Location).Path
$OutPutPath = Join-Path $Root "build-$VsArch-$VsVer-$VsCRT"
New-Item -Path $OutPutPath -ItemType Directory -Force | Out-Null
$InstallPath = Join-Path $OutPutPath 'install'
$PythonPackagesPath = Join-Path $OutPutPath 'python_packages'
New-Item -Path $PythonPackagesPath -ItemType Directory -Force | Out-Null

if (-not (Test-Path $OptionsFile -PathType Leaf))
{
    Fail "Can't find options file: $OptionsFile"
}

$genArgs = @(
    '-A', $ArchFlag,
    '-T', "$VsVer,host=x64",
    "-DCMAKE_SYSTEM_PROCESSOR=$ArchFlag",
    '-DCMAKE_SYSTEM_NAME=Windows',
    "-DCMAKE_BUILD_TYPE=$BuildType",
    "-DCMAKE_CONFIGURATION_TYPES=$BuildType",
    "-DCMAKE_INSTALL_PREFIX=$(ConvertTo-CMakePath $InstallPath)",
    "-DPYTHON3_EXECUTABLE=$(ConvertTo-CMakePath $PythonExe)",
    "-DPYTHON3_INCLUDE_DIR=$(ConvertTo-CMakePath $PyInclude)",
    "-DPYTHON3_INCLUDE_DIRS=$(ConvertTo-CMakePath $PyInclude)",
    "-DPYTHON3_LIBRARY=$(ConvertTo-CMakePath $PyLib)",
    "-DPYTHON3_NUMPY_INCLUDE_DIRS=$(ConvertTo-CMakePath $NumpyInclude)",
    "-DPYTHON3_PACKAGES_PATH=$(ConvertTo-CMakePath $PythonPackagesPath)"
)

Get-Content $OptionsFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -ne '' -and -not $line.StartsWith('#')) { $genArgs += $line }
}

if ($VsCRT -eq 'mt')
{
    $genArgs += '-DBUILD_WITH_STATIC_CRT=ON'
}
else
{
    $genArgs += '-DBUILD_WITH_STATIC_CRT=OFF'
}

# CMake 4.x refuses projects that still ask for compatibility with CMake < 3.5,
# which some OpenCV 3rdparty subprojects do; restore the old floor explicitly.
$cmakeVersionLine = (& cmake --version | Select-Object -First 1)
$cmakeMajor = 0
if ($cmakeVersionLine -match '(\d+)\.\d+')
{
    $cmakeMajor = [int]$Matches[1]
}
if ($cmakeMajor -ge 4)
{
    $genArgs += '-DCMAKE_POLICY_VERSION_MINIMUM=3.5'
    Write-Host "cmake $cmakeMajor.x detected: adding -DCMAKE_POLICY_VERSION_MINIMUM=3.5"
}

# ---------------------------------------------------------------- configure
Write-Host ''
Write-Host "cmake @genArgs -B $OutPutPath"
& cmake @genArgs -B $OutPutPath
if ($LASTEXITCODE -ne 0)
{
    Show-CMakeErrorLog $OutPutPath
    Fail "cmake configure failed with exit code $LASTEXITCODE"
}

$LoaderInit = Join-Path $OutPutPath 'python_loader/cv2/__init__.py'
if (-not (Test-Path $LoaderInit))
{
    # Generated either at configure time (python_loader/) or later under the python
    # package dir; the packing step verifies the real artifact, so only warn here.
    Write-Host "WARN: $LoaderInit not generated yet; the build step will produce the python package." -ForegroundColor Yellow
}

$Cache = Join-Path $OutPutPath 'CMakeCache.txt'
if (Test-Path $Cache)
{
    $pyCache = Select-String -Path $Cache -Pattern '^BUILD_opencv_python3:BOOL=' | Select-Object -First 1
    if ($pyCache)
    {
        Write-Host "Configured: $($pyCache.Line)"
        if ($pyCache.Line -notmatch '=ON')
        {
            Fail 'BUILD_opencv_python3 is not ON in CMakeCache.txt'
        }
    }
    $modules = Select-String -Path $Cache -Pattern '^BUILD_opencv_[a-z0-9_]+:BOOL=ON$' | ForEach-Object {
        ($_.Line -replace '^BUILD_opencv_', '') -replace ':BOOL=ON$', ''
    }
    Write-Host "Modules to build: $($modules -join ', ')"
    foreach ($required in @('core', 'imgproc', 'imgcodecs', 'python3'))
    {
        if ($modules -notcontains $required)
        {
            Fail "required opencv module '$required' is not enabled"
        }
    }
}

# ---------------------------------------------------------------- build
$LogicalProcessorsNum = 0
try
{
    $LogicalProcessorsNum = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).NumberOfLogicalProcessors
}
catch
{
    Write-Host 'WARN: cannot query logical processor count, defaulting to 2' -ForegroundColor Yellow
}
if (-not $LogicalProcessorsNum -or $LogicalProcessorsNum -lt 1) { $LogicalProcessorsNum = 2 }

Write-Host ''
Write-Host "cmake --build $OutPutPath --config $BuildType --parallel $LogicalProcessorsNum --target install"
& cmake --build $OutPutPath --config $BuildType --parallel $LogicalProcessorsNum --target install
if ($LASTEXITCODE -ne 0)
{
    Fail "cmake build failed with exit code $LASTEXITCODE"
}

# ---------------------------------------------------------------- report
$pyd = Get-ChildItem -Path $OutPutPath -Recurse -File -Filter 'cv2*.pyd' |
    Sort-Object Length -Descending | Select-Object -First 1
if (-not $pyd)
{
    Fail "build finished but no cv2*.pyd was produced under $OutPutPath"
}

$loaderDir = Join-Path $OutPutPath 'python_loader/cv2'
Write-Host ''
Write-Host 'Build result:'
Write-Host ("  python extension : {0} ({1:N2} MB)" -f $pyd.FullName, ($pyd.Length / 1MB))
Write-Host ("  python loader    : {0}" -f $loaderDir)
Write-Host ("  install dir      : {0}" -f $InstallPath)
Write-Host 'Run scripts/pack-python-wheel.ps1 to package a wheel/zip from this build directory.'
exit 0
