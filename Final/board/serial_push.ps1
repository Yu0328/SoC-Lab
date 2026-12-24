# 用 COM port 把筆電上的檔案傳到板子（板子要已登入、停在 shell 提示字元，PuTTY 要先關）
#   powershell -File serial_push.ps1 <本機檔案> <板子上的路徑> [COM11]
# 板子 UART 收太快會掉字，所以一行一行送（base64 每行 76 字），送完比對 md5
param([string]$Src, [string]$Dst, [string]$Port = 'COM11')
$ErrorActionPreference = 'Stop'
$bytes = [IO.File]::ReadAllBytes((Resolve-Path $Src))
$b64 = [Convert]::ToBase64String($bytes)
$lines = for ($i = 0; $i -lt $b64.Length; $i += 76) { $b64.Substring($i, [Math]::Min(76, $b64.Length - $i)) }
$md5 = ([BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash($bytes)) -replace '-', '').ToLower()

$p = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
$p.ReadBufferSize = 1MB
$p.Open()
function Send-Slow($t) { foreach ($ch in $t.ToCharArray()) { $p.Write([string]$ch); Start-Sleep -Milliseconds 5 } }
try {
    $p.Write("`n"); Start-Sleep 1; [void]$p.ReadExisting()
    # 關掉回顯，cat 收到的文字直接進檔案，不經過 bash 的行編輯
    Send-Slow "stty -echo; cat > /tmp/push.b64`n"
    Start-Sleep 1
    $n = 0
    foreach ($l in $lines) {
        $p.Write("$l`n")
        Start-Sleep -Milliseconds 12          # 77 bytes 在 115200 約 7 ms
        if ((++$n % 200) -eq 0) { Write-Host "$n / $($lines.Count)"; [void]$p.ReadExisting() }
    }
    Start-Sleep 1
    $p.Write([string][char]4)                  # Ctrl-D 結束 cat
    Start-Sleep 1
    Send-Slow "stty echo; base64 -d /tmp/push.b64 > $Dst && md5sum $Dst`n"
    Start-Sleep 4
    $out = $p.ReadExisting()
} finally { $p.Close() }
Write-Host $out
if ($out -match $md5) { Write-Host "PUSH_OK $Dst md5=$md5" } else { Write-Host "PUSH_FAIL expected md5=$md5"; exit 1 }
