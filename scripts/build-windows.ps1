#Requires -Version 7.2
<#
.SYNOPSIS
Builds EBOOT Studio for Windows, tests it, and packs it as a ZIP.

.DESCRIPTION
Needs a 64-bit Intel or AMD PC with Swift 6.4, the .NET 10 SDK and Visual
Studio's C++ tools. FFmpeg is downloaded and checked. Everything ends up in
build/windows.

.PARAMETER SkipTests
Packs the app without testing it first.
#>
param([switch]$SkipTests)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$ProgressPreference = 'SilentlyContinue'

$root = Split-Path $PSScriptRoot
$work = Join-Path $root 'build/windows'
$package = Join-Path $work 'EBOOT Studio'
$engine = Join-Path $package 'Engine'
$ffmpeg = Join-Path $package 'FFmpeg'
$licenses = Join-Path $package 'Licenses'

# Whoever changes the version of FFmpeg has to change its hash as well.
$ffmpegURL = 'https://github.com/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-essentials_build.zip'
$ffmpegHash = 'b9bbbb3acece000cbeec994f856649354e52c773807841e78908374b24d658fd'

# The DLLs that a program or DLL asks Windows for, from its two import tables.
function Get-Import([string]$path) {
    $reader = [Reflection.PortableExecutable.PEReader]::new([IO.File]::OpenRead($path))
    try {
        if ($reader.PEHeaders.CoffHeader.Machine -ne 'Amd64') { throw "$path isn't for 64-bit Intel and AMD processors." }
        $header = $reader.PEHeaders.PEHeader
        foreach ($table in @(
                @{ Start = $header.ImportTableDirectory.RelativeVirtualAddress; Size = 20; Name = 12 },
                @{ Start = $header.DelayImportTableDirectory.RelativeVirtualAddress; Size = 32; Name = 4 })) {
            # The last entry of a table is all zeros.
            for ($entry = $table.Start; $entry; $entry += $table.Size) {
                $name = $reader.GetSectionData($entry + $table.Name).GetReader().ReadInt32()
                if (-not $name) { break }
                $text = $reader.GetSectionData($name).GetReader()
                $text.ReadUTF8($text.IndexOf(0))
            }
        }
    }
    finally { $reader.Dispose() }
}

# Copies the DLLs `library` needs to its folder, and the ones those need, all
# but those that are part of Windows.
function Copy-Import([string]$library, [string[]]$folders) {
    $seen = @{}
    $waiting = [Collections.Generic.Queue[string]]::new()
    $waiting.Enqueue($library)
    while ($waiting.Count) {
        $user = $waiting.Dequeue()
        foreach ($name in Get-Import $user) {
            if ($seen[$name]) { continue }
            $seen[$name] = $true
            $source = $folders | ForEach-Object { Join-Path $_ $name } | Where-Object { Test-Path $_ } | Select-Object -First 1
            if ($source) {
                Copy-Item $source (Split-Path $library)
                $waiting.Enqueue($source)
            }
            elseif ($name -notlike 'api-ms-win-*' -and -not (Test-Path (Join-Path $env:SystemRoot 'System32' $name))) {
                throw "$(Split-Path $user -Leaf) needs $name, which isn't part of Windows, Swift or Visual Studio."
            }
        }
    }
}

foreach ($tool in 'swift', 'dotnet') {
    if (-not (Get-Command $tool -ErrorAction Ignore)) { throw "$tool isn't installed, or isn't in the PATH." }
}
if (Test-Path $package) { Remove-Item $package -Recurse }
New-Item $engine, $ffmpeg, $licenses -ItemType Directory | Out-Null

'Building the engine'
# Swift's newer build system is the default. This one is sure to export the
# functions the app calls.
$options = '-c', 'release', '--package-path', "$root/Shared", '--scratch-path', "$work/engine", '--build-system', 'native'
swift build @options --product EBOOTEngine
$built = swift build @options --show-bin-path | Select-Object -Last 1
Copy-Item (Join-Path $built 'EBOOTEngine.dll') $engine
Copy-Item "$root/Shared/Sources/EBOOTCore/Resources" $engine -Recurse

# Swift's own DLLs are in the PATH. Microsoft's come with Visual Studio.
$folders = @($env:PATH -split [IO.Path]::PathSeparator | Where-Object { $_ -and (Test-Path (Join-Path $_ 'swiftCore.dll')) } | Select-Object -First 1)
$locator = "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe"
if (Test-Path $locator) {
    $studio = & $locator -latest -products * -property installationPath
    $folders += @(Get-ChildItem "$studio/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1).FullName
}
Copy-Import (Join-Path $engine 'EBOOTEngine.dll') $folders

'Building the app'
$dotnet = "$work/dotnet"
dotnet publish "$root/Windows/EBOOT Studio" -c Release -r win-x64 --self-contained --artifacts-path $dotnet -o "$work/app"
Copy-Item "$work/app/*.dll" $package
Copy-Item "$work/app/EBOOTStudio.exe" "$package/EBOOT Studio.exe"

'Adding FFmpeg'
$download = Join-Path $work (Split-Path $ffmpegURL -Leaf)
if (-not (Test-Path $download)) { Invoke-WebRequest $ffmpegURL -OutFile $download }
if ((Get-FileHash $download).Hash -ne $ffmpegHash) {
    Remove-Item $download
    throw 'The FFmpeg that was downloaded is not the one this script knows.'
}
$archive = [IO.Compression.ZipFile]::OpenRead($download)
try {
    foreach ($entry in $archive.Entries | Where-Object Name -in 'ffmpeg.exe', 'ffprobe.exe', 'LICENSE', 'README.txt') {
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $ffmpeg $entry.Name))
    }
}
finally { $archive.Dispose() }

'Adding the licenses'
Copy-Item "$root/Windows/Licenses/*" $licenses
Copy-Item "$root/LICENSE" "$licenses/EBOOT Studio.txt"
Copy-Item "$root/Shared/ThirdParty/zlib/LICENSE" "$licenses/zlib.txt"
$assets = Get-Content "$dotnet/obj/EBOOTStudio/project.assets.json" -Raw | ConvertFrom-Json -AsHashtable
$packages = @($assets.packageFolders.Keys)[0]
$runtime = $assets.project.frameworks['net10.0'].downloadDependencies | Where-Object name -eq 'Microsoft.NETCore.App.Runtime.win-x64'
$runtime = "$($runtime.name.ToLower())/$($runtime.version.Trim('[', ']').Split(',')[0])"
function Copy-License([string]$name, [string]$file, [string]$as) {
    $path = $assets.libraries.Values.path | Where-Object { $_ -like "$name/*" }
    Copy-Item (Join-Path $packages ($path ?? $name) $file) (Join-Path $licenses $as)
}
Copy-License $runtime 'LICENSE.TXT' '.NET.txt'
Copy-License $runtime 'THIRD-PARTY-NOTICES.TXT' '.NET Third-Party Notices.txt'
Copy-License 'skiasharp.nativeassets.win32' 'THIRD-PARTY-NOTICES.txt' 'Skia and HarfBuzz.txt'
Copy-License 'avalonia.angle.windows.natives' 'LICENSE' 'ANGLE.txt'
Copy-License 'communitytoolkit.mvvm' 'License.md' 'Community Toolkit.txt'

if (-not $SkipTests) {
    'Testing the app with this engine and FFmpeg'
    $env:EBOOT_STUDIO_PARTS = $package
    try { dotnet run --project "$root/Windows/Tests" --artifacts-path $dotnet }
    finally { Remove-Item Env:EBOOT_STUDIO_PARTS }
}

$version = ([xml](Get-Content "$root/Windows/Directory.Build.props" -Raw)).Project.PropertyGroup.Version -replace '\.0$'
$zip = Join-Path $work "EBOOT-Studio-$version-Windows.zip"
Compress-Archive $package $zip -Force
"Done: $zip, $([Math]::Round((Get-Item $zip).Length / 1MB)) MB"
