param(
    [Parameter(Mandatory = $true)][string] $Trial,
    [string] $GpuCounter = '\GPU Engine(*)\Utilization Percentage'
)

$ErrorActionPreference = 'Stop'
$catalogTrace = Join-Path $Trial 'catalog.trace'
$playerTrace = Join-Path $Trial 'player.trace'
$deadline = [DateTime]::UtcNow.AddSeconds(70)
$playerId = 0
$catalogId = 0

# Arm the monitor before starting the isolated fixture. Discover only its tree.
while ([DateTime]::UtcNow -lt $deadline -and $playerId -eq 0) {
    if (Test-Path -LiteralPath $catalogTrace) {
        $row = Get-Content -LiteralPath $catalogTrace -ErrorAction SilentlyContinue |
            Select-String '^gui-child ([0-9]+)$' | Select-Object -First 1
        if ($row) {
            $candidateId = [int]$row.Matches[0].Groups[1].Value
            $player = Get-CimInstance Win32_Process -Filter "ProcessId = $candidateId"
            if ($player -and $player.CommandLine -match '(?:^|\s)--gui-watch-child(?:\s|$)') {
                $candidateParent = [int]$player.ParentProcessId
                $catalog = Get-CimInstance Win32_Process -Filter "ProcessId = $candidateParent"
                if ($catalog -and $catalog.ExecutablePath -ieq $player.ExecutablePath -and
                    $catalog.CommandLine -match '(?:^|\s)--watch-ui-fixture(?:\s|$)') {
                    $playerId = $candidateId
                    $catalogId = $candidateParent
                }
            }
        }
    }
    if ($playerId -eq 0) { Start-Sleep -Milliseconds 125 }
}
if ($playerId -eq 0) { throw 'No live synthetic GUI fixture process was confirmed.' }

$clock = [Diagnostics.Stopwatch]::StartNew()
$deadline = [DateTime]::UtcNow.AddSeconds(65)
while ([DateTime]::UtcNow -lt $deadline) {
    $player = Get-CimInstance Win32_Process -Filter "ProcessId = $playerId AND ParentProcessId = $catalogId"
    if (-not $player -or $player.CommandLine -notmatch '(?:^|\s)--gui-watch-child(?:\s|$)') { break }
    $roles = @{}
    $roles[$catalogId] = 'catalog'
    $roles[$playerId] = 'player'
    Get-CimInstance Win32_Process -Filter "ParentProcessId = $playerId" |
        Where-Object { $_.Name -in @('ffmpeg.exe', 'ffprobe.exe') } |
        ForEach-Object { $roles[[int]$_.ProcessId] = $_.Name }

    $decoder = @{}
    $gpuAvailable = $true
    try {
        $samples = (Get-Counter -Counter $GpuCounter -SampleInterval 1 -MaxSamples 2 -ErrorAction Stop |
            Select-Object -Last 1).CounterSamples
        foreach ($sample in $samples) {
            if ($sample.InstanceName -match '^pid_(\d+)_(luid_.+?)_phys_(\d+)_eng_(\d+)_engtype_videodecode$') {
                $processId = [int]$Matches[1]
                if ($roles.ContainsKey($processId) -and $sample.Status -eq 0) {
                    $key = "$processId/$($Matches[2])/$($Matches[3])/$($Matches[4])"
                    $decoder[$key] = [double]$sample.CookedValue
                }
            }
        }
    } catch {
        $gpuAvailable = $false
    }

    $position = $null
    if (Test-Path -LiteralPath $playerTrace) {
        $row = Get-Content -LiteralPath $playerTrace -Tail 80 -ErrorAction SilentlyContinue |
            Select-String '^ffmpeg-clock (\d+(?:\.\d+)?) ' | Select-Object -Last 1
        if ($row) {
            $position = [double]::Parse($row.Matches[0].Groups[1].Value,
                                        [Globalization.CultureInfo]::InvariantCulture)
        }
    }
    $processes = foreach ($processId in $roles.Keys) {
        $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
        if (-not $process) { continue }
        $engines = foreach ($key in $decoder.Keys) {
            if ($key.StartsWith("$processId/")) {
                $parts = $key.Split('/')
                @{adapter = $parts[1]; physical_node = $parts[2]; engine = $parts[3];
                  utilization_pct = $decoder[$key]}
            }
        }
        @{role = $roles[$processId]; pid = $processId; cpu_s = $process.CPU; video_decode = @($engines)}
    }
    @{
        elapsed_ms = $clock.ElapsedMilliseconds
        media_s = $position
        gpu_counter_available = $gpuAvailable
        processes = @($processes)
    } | ConvertTo-Json -Depth 5 -Compress
    Start-Sleep -Milliseconds 850
}
