$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'XVFNetworkMic'
$health = Join-Path $dir 'bridge.health'
$note = Join-Path $dir 'last-recovery.txt'
$exe = (Get-Process -Id $PID).Path
$script = Join-Path $PSScriptRoot 'Start-XvfMic.ps1'
$guard = [Threading.Mutex]::new($false, 'Local\XVFNetworkMicSupervisor')
try { $owner = $guard.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owner = $true }
if (!$owner) { $guard.Dispose(); return }

try {
    foreach ($name in 'NAudio.Core.dll','NAudio.Wasapi.dll') {
        [void][Reflection.Assembly]::LoadFrom((Join-Path $dir "lib/$name"))
    }
    $backoff = 1
    while ($true) {
        $child = $null
        $devices = $null
        $endpoint = $null
        try {
            $devices = [NAudio.CoreAudioApi.MMDeviceEnumerator]::new()
            $endpoint = $devices.EnumerateAudioEndPoints('Render','Active') |
                Where-Object FriendlyName -eq 'CABLE Input (VB-Audio Virtual Cable)' |
                Select-Object -First 1
            if (!$endpoint) { throw 'CABLE Input unavailable' }
            $child = Start-Process -FilePath $exe -WindowStyle Hidden -PassThru -ArgumentList @(
                '-NoProfile','-NoLogo','-NonInteractive','-WindowStyle','Hidden',
                '-File',('"' + $script + '"'),'-Worker'
            ) -RedirectStandardError (Join-Path $dir 'worker.err') -RedirectStandardOutput (Join-Path $dir 'worker.out')

            $previous = $null
            $lastPoll = [Environment]::TickCount64
            $window = $lastPoll
            $peak = 0.0
            while (!$child.HasExited) {
                Start-Sleep -Milliseconds 200
                $now = [Environment]::TickCount64
                if ($now - $lastPoll -gt 20000) { throw 'Resume or scheduling gap; reopening UDP and audio' }
                $lastPoll = $now
                $peak = [Math]::Max($peak, $endpoint.AudioMeterInformation.MasterPeakValue)
                if ($now - $window -lt 8000) { continue }
                $row = [IO.File]::ReadAllText($health).Trim() -split ' '
                if ($row.Count -ne 5 -or [int]$row[0] -ne $child.Id) { throw 'Missing worker heartbeat' }
                if ($previous) {
                    if ([long]$row[1] -le [long]$previous[1]) { throw 'No new accepted XIAO audio frames' }
                    if ([long]$row[3] -le [long]$previous[3]) { throw 'Playback callback stalled' }
                    if (([long]$row[2] - [long]$previous[2]) -ge 20 -and $peak -lt 0.000001 -and
                        !$endpoint.AudioEndpointVolume.Mute -and $endpoint.AudioEndpointVolume.MasterVolumeLevelScalar -gt 0) {
                        throw 'Nonzero XIAO input but silent virtual render endpoint'
                    }
                    $backoff = 1
                }
                $previous = $row
                $peak = 0.0
                $window = $now
            }
            throw "Worker exited ($($child.ExitCode))"
        } catch {
            [IO.File]::WriteAllText($note, ("{0:o} {1}" -f (Get-Date),$_.Exception.Message))
        } finally {
            if ($child) {
                if (!$child.HasExited) { $child.Kill(); $child.WaitForExit() }
                $child.Dispose()
            }
            if ($endpoint) { $endpoint.Dispose() }
            if ($devices) { $devices.Dispose() }
        }
        Start-Sleep -Seconds $backoff
        $backoff = [Math]::Min(60, 2*$backoff)
    }
} finally {
    $guard.ReleaseMutex()
    $guard.Dispose()
}
