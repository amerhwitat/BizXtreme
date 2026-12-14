[CmdletBinding()]
param([ValidateSet('all','no-install','clean')][string]$Mode='all')
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $PSScriptRoot
$fail = 0

function Invoke-BuildStep([string]$Command, [string[]]$Arguments, [string]$Directory) {
    Write-Host "== $Command $($Arguments -join ' ') ($Directory) =="
    Push-Location $Directory
    try {
        & $Command @Arguments
        if ($LASTEXITCODE -ne 0) { $script:fail++ }
    } catch {
        Write-Warning $_
        $script:fail++
    } finally {
        Pop-Location
    }
}

if ($Mode -ne 'no-install') {
    & (Join-Path $PSScriptRoot 'install-deps.ps1')
    if ($LASTEXITCODE -ne 0) { $fail++ }
}

$skip = '\\(\.git|node_modules|target|build|bin|obj|\.venv)\\'
$files = Get-ChildItem -Path $Root -Recurse -File | Where-Object { $_.FullName -notmatch $skip }
$manifestNames = @('package.json','pyproject.toml','requirements.txt','Cargo.toml','go.mod','pom.xml','build.gradle','build.gradle.kts','CMakeLists.txt','Package.swift','pubspec.yaml','composer.json','Gemfile')
$dirs = $files | Where-Object { $_.Name -in $manifestNames -or $_.Extension -in @('.csproj','.sln') } | Select-Object -ExpandProperty DirectoryName -Unique

foreach ($d in $dirs) {
    if (Test-Path (Join-Path $d 'package.json')) {
        if (Test-Path (Join-Path $d 'package-lock.json')) { Invoke-BuildStep 'npm' @('ci') $d }
        else { Invoke-BuildStep 'npm' @('install') $d }
        Invoke-BuildStep 'npm' @('run','build','--if-present') $d
        Invoke-BuildStep 'npm' @('test','--if-present') $d
    }
    if (Test-Path (Join-Path $d 'pyproject.toml')) {
        Invoke-BuildStep 'python' @('-m','pip','install','-e','.') $d
        $testDir = Join-Path $d 'tests'
        $pythonTests = if (Test-Path $testDir) { Get-ChildItem $testDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(test_.*|.*_test)\.py$' } | Select-Object -First 1 } else { $null }
        if ($null -ne $pythonTests) { Invoke-BuildStep 'python' @('-m','pytest') $d }
        else { Write-Host "Skipping Python tests: no test modules in $d" }
    }
    if (Test-Path (Join-Path $d 'requirements.txt')) {
        Invoke-BuildStep 'python' @('-m','pip','install','-r','requirements.txt') $d
    }
    if (Test-Path (Join-Path $d 'Cargo.toml')) {
        Invoke-BuildStep 'cargo' @('build','--workspace') $d
        Invoke-BuildStep 'cargo' @('test','--workspace') $d
    }
    if (Test-Path (Join-Path $d 'go.mod')) {
        Invoke-BuildStep 'go' @('build','./...') $d
        Invoke-BuildStep 'go' @('test','./...') $d
    }
    if (Test-Path (Join-Path $d 'pom.xml')) {
        $mvn = if (Test-Path (Join-Path $d 'mvnw.cmd')) { Join-Path $d 'mvnw.cmd' } else { 'mvn' }
        Invoke-BuildStep $mvn @('-B','test','package') $d
    }
    if ((Test-Path (Join-Path $d 'build.gradle')) -or (Test-Path (Join-Path $d 'build.gradle.kts'))) {
        $gradle = if (Test-Path (Join-Path $d 'gradlew.bat')) { Join-Path $d 'gradlew.bat' } else { 'gradle' }
        Invoke-BuildStep $gradle @('build') $d
    }
    if (Test-Path (Join-Path $d 'CMakeLists.txt')) {
        Invoke-BuildStep 'cmake' @('-S',$d,'-B',(Join-Path $d 'build')) $Root
        Invoke-BuildStep 'cmake' @('--build',(Join-Path $d 'build'),'--parallel') $Root
    }
    if (Test-Path (Join-Path $d 'Package.swift')) {
        if (Get-Command swift -ErrorAction SilentlyContinue) {
            Invoke-BuildStep 'swift' @('build') $d
            if (Test-Path (Join-Path $d 'Tests')) { Invoke-BuildStep 'swift' @('test') $d }
            else { Write-Host "Skipping Swift tests: no Tests directory in $d" }
        } else { Write-Host "Skipping Swift target: Swift toolchain unavailable on this runner" }
    }
    if (Test-Path (Join-Path $d 'pubspec.yaml')) {
        Invoke-BuildStep 'dart' @('pub','get') $d
        $testDir = Join-Path $d 'test'
        if (Test-Path $testDir) {
            $pubspec = Get-Content (Join-Path $d 'pubspec.yaml') -Raw
            if ($pubspec -match 'sdk:\s*flutter') { Invoke-BuildStep 'flutter' @('test') $d }
            else { Invoke-BuildStep 'dart' @('test') $d }
        } else { Write-Host "Skipping Dart tests: no test directory in $d" }
    }
    if (Test-Path (Join-Path $d 'composer.json')) {
        Invoke-BuildStep 'composer' @('install','--no-interaction','--prefer-dist') $d
    }
    if (Test-Path (Join-Path $d 'Gemfile')) {
        Invoke-BuildStep 'bundle' @('install') $d
        Invoke-BuildStep 'bundle' @('exec','rake') $d
    }
    if ((Test-Path (Join-Path $d '*.csproj')) -or (Test-Path (Join-Path $d '*.sln'))) {
        Invoke-BuildStep 'dotnet' @('restore') $d
        Invoke-BuildStep 'dotnet' @('build','--no-restore') $d
    }
}

Write-Host "Build complete; failures=$fail"
exit $fail
