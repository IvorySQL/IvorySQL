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
if ((Split-Path -Leaf $config) -ine 'pg_config.exe') {
    throw 'Pass the full path to pg_config.exe from the target IvorySQL installation.'
}
if (-not (Test-Path -LiteralPath (Join-Path $source 'plpgsql_check.control') -PathType Leaf)) {
    throw 'SourceDir must contain the upstream plpgsql_check sources.'
}
if (Test-Path -LiteralPath $build) {
    throw 'Use a new build directory so Meson cannot reuse a different SDK.'
}

$include = & $config --includedir-server
if ($LASTEXITCODE -ne 0 -or -not $include) { throw 'pg_config --includedir-server failed.' }
$header = Join-Path $include 'pg_config.h'
if (-not (Test-Path -LiteralPath $header -PathType Leaf) -or
    -not (Select-String -LiteralPath $header -Pattern '^\s*#define\s+PACKAGE_IVORYSQL_VERSION\s+' -Quiet)) {
    throw 'The specified SDK does not have an IvorySQL server configuration header.'
}
$lib = & $config --libdir
if ($LASTEXITCODE -ne 0 -or -not $lib) { throw 'pg_config --libdir failed.' }
if (-not (Test-Path -LiteralPath (Join-Path $lib 'postgres.lib') -PathType Leaf)) {
    throw 'Missing postgres.lib in the selected IvorySQL SDK.'
}

$oldPath = $env:PATH
$oldCompiler = $env:CC
try {
    $env:PATH = (Split-Path -Parent $config) + ';' + $oldPath
    $null = Get-Command cl.exe -CommandType Application -ErrorAction Stop
    $env:CC = 'cl'
    $meson = (Get-Command meson -CommandType Application -ErrorAction Stop).Source
    & $meson setup --backend=ninja --buildtype=release $build $source
    if ($LASTEXITCODE -ne 0) { throw 'Meson configuration failed.' }
    & $meson compile -C $build
    if ($LASTEXITCODE -ne 0) { throw 'plpgsql_check compilation failed.' }
    if ($Install) {
        & $meson install -C $build --no-rebuild
        if ($LASTEXITCODE -ne 0) { throw 'plpgsql_check installation failed.' }
    }
} finally {
    $env:PATH = $oldPath
    $env:CC = $oldCompiler
}
