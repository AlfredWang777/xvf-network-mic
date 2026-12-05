param([switch]$Probe, [switch]$Worker)
$ErrorActionPreference = 'Stop'
$lib = Join-Path $env:LOCALAPPDATA 'XVFNetworkMic/lib'
if (!$Probe -and !$Worker) {
    & (Join-Path $PSScriptRoot 'Watch-XvfMic.ps1')
    return
}
$assemblies = @('NAudio.Core.dll', 'NAudio.Wasapi.dll') | ForEach-Object {
    $path = Join-Path $lib $_
    [void][Reflection.Assembly]::LoadFrom($path)
    $path
}
$references = @(Get-ChildItem -LiteralPath (Join-Path $PSHOME 'ref') -Filter '*.dll' |
    Select-Object -ExpandProperty FullName) + $assemblies
Add-Type -Path (Join-Path $PSScriptRoot 'Bridge.cs') -ReferencedAssemblies $references
try {
    [XvfWindowsMic]::Run($Probe.IsPresent)
} catch {
    if ($Worker) {
        $cause = $_.Exception.GetBaseException()
        $entry = '{0:o} pid={1} {2} 0x{3:X8} {4}' -f (Get-Date),$PID,$cause.GetType().Name,$cause.HResult,$cause.Message
        [IO.File]::WriteAllText((Join-Path $env:LOCALAPPDATA 'XVFNetworkMic/last-worker-error.txt'),$entry)
    }
    throw
}
