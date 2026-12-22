# Runs DAX queries against the model open in Power BI Desktop. Read only.
# Input: JSON file {"name": "query"}. Output: JSON file {"name": [rows]}.
param([Parameter(Mandatory)][string]$Queries, [Parameter(Mandatory)][string]$Out, [string]$Title = 'Olist')
$ErrorActionPreference = 'Stop'
$desktop = @(Get-Process PBIDesktop -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq $Title -or $_.MainWindowTitle -like "$Title - *" })
if ($desktop.Count -ne 1) { [Console]::Error.WriteLine("ABERTO: $($desktop.Count)"); exit 3 }
$engine = Get-CimInstance Win32_Process -Filter "Name='msmdsrv.exe' and ParentProcessId=$($desktop[0].Id)"
$port = (Get-NetTCPConnection -OwningProcess $engine.ProcessId -State Listen | Where-Object LocalAddress -eq '127.0.0.1' | Select-Object -First 1).LocalPort
[void][Reflection.Assembly]::LoadFrom((Join-Path (Split-Path $desktop[0].Path) 'Microsoft.PowerBI.AdomdClient.dll'))
$cn = New-Object Microsoft.AnalysisServices.AdomdClient.AdomdConnection("Data Source=localhost:$port")
$cn.Open()
try {
    $result = [ordered]@{}
    $in = [IO.File]::ReadAllText($Queries, [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($q in $in.PSObject.Properties) {
        $cmd = $cn.CreateCommand(); $cmd.CommandText = $q.Value
        $r = $cmd.ExecuteReader(); $rows = New-Object Collections.ArrayList
        while ($r.Read()) {
            $row = [ordered]@{}
            for ($i = 0; $i -lt $r.FieldCount; $i++) {
                $v = $r.GetValue($i)
                if ($v -is [DBNull]) { $v = $null } elseif ($v -is [datetime]) { $v = $v.ToString('yyyy-MM-dd') }
                $row[$r.GetName($i)] = $v
            }
            [void]$rows.Add($row)
        }
        $r.Close(); $result[$q.Name] = $rows
    }
    [IO.File]::WriteAllText($Out, ($result | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding $false))
} finally { $cn.Close() }
