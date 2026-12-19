# Pre-load DnsClient and run a throwaway warm-up so the first resolver does not pay module autoload latency.
Import-Module DnsClient -ErrorAction SilentlyContinue
$targets = [ordered]@{ 'Cloudflare' = '1.1.1.1'; 'Google' = '8.8.8.8'; 'Quad9' = '9.9.9.9'; 'AdGuard' = '94.140.14.14' }
$names = @('example.com', 'microsoft.com', 'wikipedia.org', 'github.com')
try { $null = Resolve-DnsName -Name 'example.com' -Server '1.1.1.1' -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop } catch { Write-Verbose "Warm-up lookup skipped." }

# Interleave queries across resolvers to reduce burst/cache bias.
$samples = @{}
foreach ($k in $targets.Keys) { $samples[$k] = [System.Collections.ArrayList]::new() }

foreach ($n in $names) {
    foreach ($k in $targets.Keys) {
        $ip = $targets[$k]
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $null = Resolve-DnsName -Name $n -Server $ip -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
            $sw.Stop()
            [void]$samples[$k].Add($sw.Elapsed.TotalMilliseconds)
        } catch { Write-Verbose "Lookup of $n via $ip failed: $($_.Exception.Message)" }
    }
}

$rows = foreach ($k in $targets.Keys) {
    $ip = $targets[$k]
    $times = @($samples[$k] | Sort-Object)
    if ($times.Count -gt 0) {
        $mid = [int][math]::Floor($times.Count / 2)
        $median = if (($times.Count % 2) -eq 1) { $times[$mid] } else { ($times[$mid - 1] + $times[$mid]) / 2.0 }
        $medRounded = [math]::Round($median, 1)
        Write-Host ("{0,-11} {1,-15} {2,7} ms median  ({3}/{4} lookups ok)" -f $k, $ip, $medRounded, $times.Count, $names.Count)
        [pscustomobject]@{ Name = $k; Median = $medRounded; Ok = $times.Count }
    } else {
        Write-Host ("{0,-11} {1,-15}  no response" -f $k, $ip)
    }
}

# Prefer resolvers with the highest success count first, then lowest median latency.
$best = $rows | Sort-Object @{ Expression = 'Ok'; Descending = $true }, @{ Expression = 'Median'; Ascending = $true } | Select-Object -First 1
if ($best) { Write-Output "Fastest reliable resolver from this network: $($best.Name) ($($best.Median) ms median, $($best.Ok)/$($names.Count) ok)" }
