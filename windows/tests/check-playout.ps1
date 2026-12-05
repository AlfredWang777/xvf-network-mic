param([string]$Source = (Join-Path $PSScriptRoot '../Bridge.cs'))
$ErrorActionPreference = 'Stop'
$lib = Join-Path $env:LOCALAPPDATA 'XVFNetworkMic/lib'
$assemblies = foreach ($name in 'NAudio.Core.dll','NAudio.Wasapi.dll') {
    $path = Join-Path $lib $name
    [void][Reflection.Assembly]::LoadFrom($path)
    $path
}
$references = @(Get-ChildItem (Join-Path $PSHOME 'ref') -Filter '*.dll' | Select-Object -ExpandProperty FullName) + $assemblies
Add-Type -Path @($Source, (Join-Path $PSScriptRoot 'PlayoutCheck.cs')) -ReferencedAssemblies $references
[PlayoutCheck]::Run()
