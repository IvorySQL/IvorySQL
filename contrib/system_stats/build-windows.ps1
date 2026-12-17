[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PgConfig,
    [Parameter(Mandatory)][string]$SourceDir,
    [Parameter(Mandatory)][string]$BuildDir,
    [switch]$Install
)

$ErrorActionPreference = 'Stop'
$config = (Get-Item -LiteralPath $PgConfig).FullName
$source = (Get-Item -LiteralPath $SourceDir).FullName
$build = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BuildDir)

function Get-SdkPath([string]$option) {
    $path = & $config $option
    if ($LASTEXITCODE -ne 0 -or -not $path) { throw "pg_config $option failed" }
    return (Get-Item -LiteralPath $path).FullName
}

$server = Get-SdkPath '--includedir-server'
if (-not (Select-String -LiteralPath (Join-Path $server 'pg_config.h') -Pattern '^\s*#define\s+PACKAGE_IVORYSQL_VERSION\s+' -Quiet)) {
    throw 'Select pg_config.exe from the target IvorySQL server SDK.'
}
$lib = Get-SdkPath '--libdir'
$null = Get-Item -LiteralPath (Join-Path $lib 'postgres.lib')
$project = (Get-Item -LiteralPath (Join-Path $source 'system_stats.vcxproj')).FullName
$control = Get-Item -LiteralPath (Join-Path $source 'system_stats.control')
$null = Get-Item -LiteralPath (Join-Path $source 'system_stats--4.0.sql')
if (Test-Path -LiteralPath $build) { throw 'Use a new build directory to avoid reusing objects from a different SDK.' }
if ($Install) {
    $dllDest = Get-SdkPath '--pkglibdir'
    $sqlDest = Join-Path (Get-SdkPath '--sharedir') 'extension'
    $null = Get-Item -LiteralPath $sqlDest
}

$msbuild = (Get-Command MSBuild.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$oldCl = $env:CL
try {
    $env:CL = "$oldCl /std:c11".Trim()
    & $msbuild $project /nologo /t:Build /p:Configuration=Release /p:Platform=x64 `
        /p:PlatformToolset=v143 /p:WindowsTargetPlatformVersion=10.0 `
        "/p:PG_INCLUDE_DIR=$(Split-Path -Parent $server)" "/p:PG_LIB_DIR=$lib" `
        "/p:OutDir=$build/bin/" "/p:IntDir=$build/obj/"
    if ($LASTEXITCODE -ne 0) { throw 'system_stats MSBuild failed.' }
} finally {
    $env:CL = $oldCl
}
$dll = Get-Item -LiteralPath (Join-Path $build 'bin/system_stats.dll')
if ($Install) {
    Copy-Item -LiteralPath $dll.FullName -Destination $dllDest
    Copy-Item -LiteralPath $control.FullName -Destination $sqlDest
    Get-ChildItem -LiteralPath $source -File -Filter 'system_stats--*.sql' | Copy-Item -Destination $sqlDest
}
