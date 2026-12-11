<#
.SYNOPSIS
Package a trimmed OpenCV python build into a wheel plus a drop-in cv2 folder zip.

.DESCRIPTION
Takes the build directory produced by build-opencv4-win-python.ps1 and creates:
  dist/opencv_python_headless-<ver>-cp38-cp38-win32.whl   (pip install)
  dist/cv2-<ver>-cp38-win32-trimmed.zip                   (drop-in cv2 folder)
  dist/SHA256SUMS.txt

The staged package is a flat cv2/ directory (cv2.pyd next to __init__.py), which
is the same layout the official opencv-python wheels use, so the OpenCV python
loader inside __init__.py finds the extension unchanged.

Examples:
  .\scripts\pack-python-wheel.ps1 -BuildDir opencv-4.11.0\build-x86-v142-mt -OpenCVDir opencv-4.11.0
  .\scripts\pack-python-wheel.ps1 -BuildDir build-x86-v142-mt -OpenCVDir ..\opencv-4.11.0 -SkipSmokeTest

.PARAMETER BuildDir
OpenCV build directory (contains python_loader/cv2 and the built cv2*.pyd).

.PARAMETER OpenCVDir
OpenCV source checkout (used for LICENSE files).

.PARAMETER OutDir
Output directory, defaults to dist.

.PARAMETER PyExe
python.exe used to run the packaging helpers and the smoke test.
#>

param (
    [Parameter(Mandatory = $true)]
    [string] $BuildDir,

    [Parameter(Mandatory = $true)]
    [string] $OpenCVDir,

    [Parameter(Mandatory = $false)]
    [string] $OutDir = 'dist',

    [Parameter(Mandatory = $false)]
    [string] $PyExe = '',

    [Parameter(Mandatory = $false)]
    [string] $OpenCVVersion = '4.11.0',

    [Parameter(Mandatory = $false)]
    [string] $WheelVersion = '4.11.0.86',

    [Parameter(Mandatory = $false)]
    [string] $DistName = 'opencv-python-headless',

    [Parameter(Mandatory = $false)]
    [switch] $SkipSmokeTest
)

$ErrorActionPreference = 'Stop'
Set-PSDebug -Trace 0

function Fail([string] $Message)
{
    Write-Host "ERROR: $Message" -ForegroundColor Red
    exit 1
}

function Write-AsciiFile([string] $Path, [string] $Content)
{
    Set-Content -Path $Path -Value $Content -Encoding ascii
}

# ------------------------------------------------------------------ locate tools
if (-not $PyExe)
{
    if ($env:pythonLocation)
    {
        $PyExe = Join-Path $env:pythonLocation 'python.exe'
    }
    elseif (Get-Command python -ErrorAction SilentlyContinue)
    {
        $PyExe = (Get-Command python).Source
    }
    else
    {
        Fail 'python.exe not found. Pass -PyExe <path> or set pythonLocation.'
    }
}
if (-not (Test-Path $PyExe)) { Fail "PyExe not found: $PyExe" }
$PyExe = (Resolve-Path $PyExe).Path

if (-not (Test-Path $BuildDir -PathType Container)) { Fail "BuildDir not found: $BuildDir" }
$BuildDir = (Resolve-Path $BuildDir).Path
$OpenCVDir = (Resolve-Path $OpenCVDir).Path
if (-not [System.IO.Path]::IsPathRooted($OutDir))
{
    $OutDir = Join-Path (Get-Location).Path $OutDir
}
New-Item -Path $OutDir -ItemType Directory -Force | Out-Null

$LoaderDir = $null
$loaderCandidates = @(
    (Join-Path $BuildDir 'python_packages/cv2'),
    (Join-Path $BuildDir 'install/python/cv2'),
    (Join-Path $BuildDir 'python_loader/cv2')
)
foreach ($candidate in $loaderCandidates)
{
    if (Test-Path (Join-Path $candidate '__init__.py'))
    {
        $LoaderDir = $candidate
        break
    }
}
if (-not $LoaderDir)
{
    Fail "OpenCV python loader (cv2/__init__.py) not found. Looked in: $($loaderCandidates -join '; ')"
}

$pyd = Get-ChildItem -Path $BuildDir -Recurse -File -Filter 'cv2*.pyd' |
    Sort-Object Length -Descending | Select-Object -First 1
if (-not $pyd)
{
    Fail "no cv2*.pyd found under $BuildDir"
}
if ($pyd.Length -lt 1MB)
{
    Fail "suspicious python extension ($($pyd.Length) bytes): $($pyd.FullName)"
}

$PyTag = (& $PyExe -c "import sys, sysconfig; v = '%d%d' % sys.version_info[:2]; print('cp%s-cp%s-%s' % (v, v, sysconfig.get_platform().replace('-', '_').replace('.', '_')))").Trim()
$PyShortTag = (& $PyExe -c "import sys, sysconfig; v = '%d%d' % sys.version_info[:2]; print('cp%s-%s' % (v, sysconfig.get_platform().replace('-', '_').replace('.', '_')))").Trim()
$PyMajorMinor = (& $PyExe -c "import sys; print('%d.%d' % sys.version_info[:2])").Trim()
$PyMinor = $PyMajorMinor.Split('.')[1]
Write-Host "Python : $PyExe ($PyMajorMinor, tag $PyTag)"
Write-Host "Build  : $BuildDir"
Write-Host "Output : $OutDir"

# ------------------------------------------------------------------ stage package
$DistInfoName = ('{0}-{1}.dist-info' -f $DistName.Replace('-', '_'), $WheelVersion)
$Staging = Join-Path $OutDir 'staging'
if (Test-Path $Staging) { Remove-Item -Path $Staging -Recurse -Force }
$cv2Dir = Join-Path $Staging 'cv2'
$distInfoDir = Join-Path $Staging $DistInfoName
New-Item -Path $cv2Dir -ItemType Directory -Force | Out-Null
New-Item -Path $distInfoDir -ItemType Directory -Force | Out-Null

$initPy = Join-Path $LoaderDir '__init__.py'
if (-not (Test-Path $initPy)) { Fail "missing loader file: $initPy" }
Copy-Item -Path $initPy -Destination (Join-Path $cv2Dir '__init__.py') -Force

# load_config_py2.py / load_config_py3.py are only generated for the enabled
# python versions; a python3-only build has no python2 loader.
$loaderHelpers = Get-ChildItem -Path $LoaderDir -File -Filter 'load_config_py*.py' -ErrorAction SilentlyContinue
foreach ($helper in $loaderHelpers)
{
    Copy-Item -Path $helper.FullName -Destination (Join-Path $cv2Dir $helper.Name) -Force
}
if (-not ($loaderHelpers | Where-Object { $_.Name -eq 'load_config_py3.py' }))
{
    Write-Host 'WARN: load_config_py3.py was not generated by this build; the loader may fail to import.' -ForegroundColor Yellow
}

# OpenCV's loader imports every subpackage that has __init__.py (cv2.misc,
# cv2.mat_wrapper, cv2.utils, cv2.typing). cv2.Mat itself is installed by
# mat_wrapper, so keep these pure-python subpackages for API parity with the
# official wheel (".pyi" stubs are type-checker only and are skipped).
foreach ($sub in @('misc', 'mat_wrapper', 'utils', 'typing'))
{
    $subSrc = Join-Path $LoaderDir $sub
    if (-not (Test-Path $subSrc -PathType Container)) { continue }
    $subDst = Join-Path $cv2Dir $sub
    New-Item -Path $subDst -ItemType Directory -Force | Out-Null
    $copied = 0
    Get-ChildItem -Path $subSrc -Recurse -File | Where-Object {
        $_.Extension -ne '.pyi' -and $_.FullName -notlike '*__pycache__*'
    } | ForEach-Object {
        $relative = $_.FullName.Substring($subSrc.Length).TrimStart('\', '/')
        $target = Join-Path $subDst $relative
        $parentDir = Split-Path -Parent $target
        if (-not (Test-Path $parentDir)) { New-Item -Path $parentDir -ItemType Directory -Force | Out-Null }
        Copy-Item -Path $_.FullName -Destination $target -Force
        $copied++
    }
    if ($copied -gt 0) { Write-Host "included python subpackage: cv2/$sub ($copied files)" }
}

$pydTarget = Join-Path $cv2Dir 'cv2.pyd'
Copy-Item -Path $pyd.FullName -Destination $pydTarget -Force

$stub = Get-ChildItem -Path $BuildDir -Recurse -File -Filter '__init__.pyi' -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($stub)
{
    Copy-Item -Path $stub.FullName -Destination (Join-Path $cv2Dir '__init__.pyi') -Force
}

# config.py / config-3.x.py: no external DLL directories, flat extension layout
Write-AsciiFile (Join-Path $cv2Dir 'config.py') @'
BINARIES_PATHS = []
'@

$configPy3 = @'
import os

PYTHON_EXTENSIONS_PATHS = [LOADER_DIR]
'@
Write-AsciiFile (Join-Path $cv2Dir ('config-3.{0}.py' -f $PyMinor)) $configPy3
Write-AsciiFile (Join-Path $cv2Dir 'config-3.py') $configPy3

$versionPy = @"
opencv_version = "$OpenCVVersion"
ci_build = False
headless = True
"@
Write-AsciiFile (Join-Path $cv2Dir 'version.py') $versionPy

# licenses: OpenCV itself plus the bundled third party projects
$licenseSrc = Join-Path $OpenCVDir 'LICENSE'
if (-not (Test-Path $licenseSrc)) { Fail "OpenCV LICENSE not found: $licenseSrc" }
Copy-Item -Path $licenseSrc -Destination (Join-Path $cv2Dir 'LICENSE.txt') -Force

$thirdPartyRoot = Join-Path $OpenCVDir '3rdparty'
if (Test-Path $thirdPartyRoot)
{
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('Third party licenses bundled with this OpenCV build.')
    $parts.Add('')
    $totalLength = 0
    $licenseFiles = Get-ChildItem -Path $thirdPartyRoot -Recurse -File -Include 'LICENSE*', 'COPYING*' -ErrorAction SilentlyContinue |
        Sort-Object FullName
    foreach ($file in $licenseFiles)
    {
        if ($file.Length -gt 200KB) { continue }
        if ($totalLength -gt 2MB) { break }
        $relative = $file.FullName.Substring($OpenCVDir.Length).TrimStart('\', '/')
        $parts.Add(('===== {0} =====' -f $relative))
        $parts.Add((Get-Content $file.FullName -Raw))
        $parts.Add('')
        $totalLength += $file.Length
    }
    Write-AsciiFile (Join-Path $cv2Dir 'LICENSE-3RD-PARTY.txt') ($parts -join [Environment]::NewLine)
}

# ------------------------------------------------------------------ dist-info
$nextMinor = [int]$PyMinor + 1
$metadata = @"
Metadata-Version: 2.1
Name: $DistName
Version: $WheelVersion
Summary: OpenCV $OpenCVVersion trimmed to core/imgproc/imgcodecs with Python bindings
Home-page: https://github.com/LambolAlee/OpenCVBuilder
Author: OpenCVBuilder
License: Apache-2.0
Requires-Python: >=$PyMajorMinor,<3.$nextMinor
Requires-Dist: numpy>=1.19.5,<3
Classifier: Programming Language :: Python :: 3
Classifier: Operating System :: Microsoft :: Windows
Classifier: License :: OSI Approved :: Apache Software License
Description-Content-Type: text/markdown

Trimmed OpenCV $OpenCVVersion for CPython $PyMajorMinor on Windows ($PyTag).

Only these OpenCV modules are compiled in: core, imgproc, imgcodecs, python3.
Not available in this build: highgui (imshow/namedWindow/waitKey), videoio
(VideoCapture/VideoWriter), dnn, photo, features2d, calib3d, objdetect, ml.
Image codecs: BMP, PNG, JPEG. TIFF/WebP/OpenEXR/JPEGXL are not available.

Everything needed for the usual OCR preprocessing (cvtColor, resize,
threshold, morphology, contours, perspective transform, putText, imread,
imwrite, imencode/imdecode) is present.

Built with a static CRT (/MT), so no VC++ redistributable is required.
"@
Write-AsciiFile (Join-Path $distInfoDir 'METADATA') $metadata

$wheelMeta = @"
Wheel-Version: 1.0
Generator: OpenCVBuilder-windows-python
Root-Is-Purelib: false
Tag: $PyTag
"@
Write-AsciiFile (Join-Path $distInfoDir 'WHEEL') $wheelMeta

# never ship interpreter bytecode or transient files inside the artifacts
Get-ChildItem -Path $cv2Dir -Recurse -Directory -Filter '__pycache__' -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ build wheel
Write-Host ''
Write-Host 'Building wheel...'
& $PyExe (Join-Path $PSScriptRoot 'build-wheel.py') --root $Staging --dist-info $DistInfoName --out $OutDir
if ($LASTEXITCODE -ne 0) { Fail "build-wheel.py failed with exit code $LASTEXITCODE" }

$expectedWheel = ('{0}-{1}.whl' -f ($DistInfoName -replace '\.dist-info$', ''), $PyTag)
$whlPath = Join-Path $OutDir $expectedWheel
if (-not (Test-Path $whlPath)) { Fail "wheel was not produced: $whlPath" }
$whl = Get-Item $whlPath

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($whl.FullName)
try
{
    $entryNames = @($archive.Entries | ForEach-Object { $_.FullName })
}
finally
{
    $archive.Dispose()
}
foreach ($required in @('cv2/cv2.pyd', 'cv2/__init__.py', 'cv2/config-3.py', "$DistInfoName/METADATA", "$DistInfoName/RECORD"))
{
    if ($entryNames -notcontains $required) { Fail "wheel is missing $required" }
}
Write-Host ("wheel : {0} ({1:N2} MB, {2} entries)" -f $whl.Name, ($whl.Length / 1MB), $entryNames.Count)

# ------------------------------------------------------------------ drop-in zip
$zipName = 'cv2-{0}-{1}-trimmed.zip' -f $WheelVersion, $PyShortTag
Write-Host "zip   : $zipName"
$zipPath = Join-Path $OutDir $zipName
if (Test-Path $zipPath) { Remove-Item -Path $zipPath -Force }
Compress-Archive -Path (Join-Path $Staging 'cv2') -DestinationPath $zipPath -CompressionLevel Optimal
Write-Host ("zip   : {0} ({1:N2} MB)" -f $zipName, ((Get-Item $zipPath).Length / 1MB))

# ------------------------------------------------------------------ smoke test
if (-not $SkipSmokeTest)
{
    Write-Host ''
    Write-Host 'Running smoke test...'
    & $PyExe -s (Join-Path $PSScriptRoot 'smoke-test-cv2.py') --cv2-root $Staging --pyd $pydTarget --version $OpenCVVersion
    if ($LASTEXITCODE -ne 0) { Fail "smoke test failed with exit code $LASTEXITCODE" }
}

# ------------------------------------------------------------------ checksums
$sums = @()
foreach ($file in @($whl.FullName, $zipPath))
{
    $hash = (Get-FileHash -Path $file -Algorithm SHA256).Hash.ToLowerInvariant()
    $sums += ('{0}  {1}' -f $hash, (Split-Path $file -Leaf))
}
$sumsPath = Join-Path $OutDir 'SHA256SUMS.txt'
Write-AsciiFile $sumsPath ($sums -join [Environment]::NewLine)

Write-Host ''
Write-Host 'Artifacts:'
Get-ChildItem -Path $OutDir -File | Where-Object { $_.Extension -in @('.whl', '.zip', '.txt') } |
    Sort-Object Name | ForEach-Object {
        Write-Host ("  {0,-70} {1,10:N2} MB" -f $_.Name, ($_.Length / 1MB))
    }
Write-Host ''
Write-Host ("Extension size: {0:N2} MB" -f ((Get-Item $pydTarget).Length / 1MB))
return
