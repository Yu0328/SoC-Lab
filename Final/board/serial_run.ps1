# 在板子上跑指令（COM port，PuTTY 要先關）。看到 login: 會自動用 root/root 登入
#   powershell -File serial_run.ps1 "<指令1>" "<指令2>" ...   每個指令等 4 秒（指令前加 "N|" 可改成等 N 秒）
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Cmds)
$p = New-Object System.IO.Ports.SerialPort 'COM11', 115200, 'None', 8, 'One'
$p.ReadBufferSize = 1MB
$p.Open()
function Send-Slow($t) { foreach ($ch in $t.ToCharArray()) { $p.Write([string]$ch); Start-Sleep -Milliseconds 5 } }   # 板子收太快會掉字
try {
    $p.Write("`n"); Start-Sleep 2
    $s = $p.ReadExisting()
    if ($s -match 'login:') {
        Send-Slow "root`n"; Start-Sleep 2; [void]$p.ReadExisting()
        Send-Slow "root`n"; Start-Sleep 5; [void]$p.ReadExisting()
        Write-Host "(logged in)"
    }
    foreach ($c in $Cmds) {
        $w = 4
        if ($c -match '^(\d+)\|(.*)$') { $w = [int]$Matches[1]; $c = $Matches[2] }
        Send-Slow "$c`n"; Start-Sleep $w
        Write-Host $p.ReadExisting()
    }
} finally { $p.Close() }
