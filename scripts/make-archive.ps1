<#
Build this machine's archive of a released library, on Windows. It is
make-archive.sh for this platform, which says what each argument is.

The archive and its pin are in <Work>\out, and the last line printed is the
archive's name.
#>
param(
    [Parameter(Mandatory = $true)][ValidateSet("ffmpeg", "pdfium")][string]$Library,
    [Parameter(Mandatory = $true)][string]$Tag,
    [Parameter(Mandatory = $true)][string]$Work,
    [Parameter(Mandatory = $true)][string]$Packer,
    [Parameter(Mandatory = $true)][string]$Machine,
    [Parameter(Mandatory = $true)][string]$Url
)
$ErrorActionPreference = "Stop"
$github = "https://github.com/jowharshamshiri"

function Invoke-Native([string]$File, [string[]]$Arguments) {
    # Windows PowerShell makes an error of what a program writes to stderr
    # while the preference is Stop; its exit code is what says it failed.
    $ErrorActionPreference = "Continue"
    & $File @Arguments 2>&1 | ForEach-Object { [Console]::Error.WriteLine("$_") }
    if ($LASTEXITCODE -ne 0) { throw "$File $($Arguments -join ' ') failed (exit $LASTEXITCODE)" }
}

if ($Work -match '\\Users\\') { throw "$Work is under a home folder, and its path would be in the library" }
if ($Work -notmatch '^[A-Za-z]:\\') { throw "$Work is not an absolute path" }
if (Test-Path -LiteralPath $Work) { throw "$Work is there already; an archive is made from nothing" }

$crate = if ($Library -eq "ffmpeg") { "ffmpeg-bundle" } else { "pdfium-render-bundled" }
New-Item -ItemType Directory -Path "$Work\out" | Out-Null
Invoke-Native "git" @("clone", "--quiet", "--depth", "1", "--branch", $Tag, "$github/$crate", "$Work\source")
$commit = (& git -C "$Work\source" rev-parse HEAD).Trim()
Invoke-Native "cargo" @("install", "--quiet", "--locked", "--git", "$github/ffmpeg-bundle", "--rev", $Packer, "--root", "$Work\tools", "bundle-archive")

# Nothing of the caller's reaches the compilers but what is given here.
foreach ($name in @("CFLAGS", "TARGET_CFLAGS", "CL", "_CL_", "PDFIUM_STATIC_LIB_PATH")) {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}
$env:FFMPEG_BUNDLE_FROM_SOURCE = "1"
$env:FFMPEG_BUNDLE_BUILD_DIR = "$Work\build"
$env:PDFIUM_BUNDLE_FROM_SOURCE = "1"
$env:PDFIUM_BUNDLE_DIST_DIR = "$Work\build\dist"
$env:PDFIUM_BUILD_DIR = "$Work\pdfium"
# The static C runtime, which both libraries are compiled for.
$env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = "-C target-feature=+crt-static"
$build = @("build", "--manifest-path", "$Work\source\Cargo.toml")
if ($Library -eq "pdfium") { $build += @("--no-default-features", "--features", "static,pdfium_latest,image") }
Invoke-Native "cargo" $build

$dists = @(Get-ChildItem -LiteralPath "$Work\build" -Directory -Filter "dist-*")
if ($dists.Count -ne 1 -or -not (Test-Path -LiteralPath "$($dists[0].FullName)\build.txt")) {
    throw "the build left no one library with a build.txt in $Work\build"
}
if ($Library -eq "pdfium") {
    $compiler = (& "$Work\pdfium\pdfium\third_party\llvm-build\Release+Asserts\bin\clang-cl.exe" --version | Select-Object -First 1)
}
else {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    $installed = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath).Trim()
    $toolset = (Get-Content -LiteralPath "$installed\VC\Auxiliary\Build\Microsoft.VCToolsVersion.default.txt" -Raw).Trim()
    $compiler = "MSVC $toolset"
}
& "$Work\tools\bin\bundle-archive.exe" $dists[0].FullName "$Work\out" $Url "tag=$Tag" "commit=$commit" `
    "compiler=$compiler" "machine=$Machine" "system=Windows $([Environment]::OSVersion.Version)"
if ($LASTEXITCODE -ne 0) { throw "bundle-archive failed (exit $LASTEXITCODE)" }
