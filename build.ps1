# Build sieve.exe with MSVC: cl /O2 /openmp /Zi (PDB lets uProf resolve functions).
$vcvars = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -find "VC\Auxiliary\Build\vcvars64.bat"
if (-not $vcvars) { throw "vcvars64.bat not found: install Visual Studio Build Tools (C++ workload)" }
$env:PATH += ";${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer"  # vcvars calls vswhere
Push-Location $PSScriptRoot
cmd /c "`"$vcvars`" >nul && cl /nologo /O2 /openmp /Zi /EHsc /Fe:sieve.exe sieve.cpp /link /DEBUG"
$code = $LASTEXITCODE
Pop-Location
if ($code -ne 0) { throw "build failed ($code)" }
