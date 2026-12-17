# 影像加解密 demo（彩色照片 → PPM、測試圖 → PGM）（板子要已 start.sh 載好 PL 和 driver、停在 shell；PuTTY 要先關）
#   powershell -File board\crypt_run.ps1 [圖片路徑] [COM11]
# 傳 plain.$ext → 板子上加密、解密、用錯的 key 解密 → 三張拉回來 → 和原圖並排顯示
param([string]$Image = '', [string]$Port = 'COM11')
$ErrorActionPreference = 'Stop'
$final = Split-Path $PSScriptRoot
$hw4 = Join-Path $final '..\HW4'
$out = Join-Path $final 'build\crypt'
$py = (Get-Command python).Source

Remove-Item "$out\plain.p?m" -ErrorAction SilentlyContinue
if ($Image) { & $py "$final\pc\crypt_demo.py" prep $Image } else { & $py "$final\pc\crypt_demo.py" prep }
$ext = if (Test-Path "$out\plain.ppm") { 'ppm' } else { 'pgm' }   # 彩色 PPM 或灰階 PGM
& "$hw4\serial_push.ps1" "$out\plain.$ext" "/root/axicrypt/plain.$ext" $Port
if ($LASTEXITCODE) { exit 1 }
& "$hw4\serial_run.ps1" "6|cd /root/axicrypt && ./axicrypt file xtea 3 plain.$ext enc.$ext && ./axicrypt file xtea 3 enc.$ext dec.$ext && ./axicrypt file xtea 4 enc.$ext wrong.$ext && cmp plain.$ext dec.$ext && echo RESTORE_OK"

# 從板子拉檔：md5sum + base64 印到序列埠，收到 __END__ 為止
function Pull-File($remote, $local) {
    $p = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
    $p.ReadBufferSize = 4MB
    $p.Open()
    try {
        [void]$p.ReadExisting()
        foreach ($ch in "md5sum $remote; base64 $remote; echo __END__`n".ToCharArray()) { $p.Write([string]$ch); Start-Sleep -Milliseconds 5 }
        $buf = ''; $t0 = Get-Date
        while ($buf -notmatch '(?m)^__END__' -and ((Get-Date) - $t0).TotalSeconds -lt 120) { Start-Sleep -Milliseconds 200; $buf += $p.ReadExisting() }
    } finally { $p.Close() }
    if ($buf -notmatch '(?m)^__END__') { throw "pull $remote timeout" }
    $md5 = [regex]::Match($buf, '(?m)^([0-9a-f]{32})\s').Groups[1].Value
    $b64 = ($buf -split "`r?`n" | Where-Object { $_ -match '^[A-Za-z0-9+/=]+$' }) -join ''
    $bytes = [Convert]::FromBase64String($b64)
    [IO.File]::WriteAllBytes($local, $bytes)
    $got = ([BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash($bytes)) -replace '-', '').ToLower()
    if ($got -ne $md5) { throw "pull $remote md5 不符（$got vs $md5）" }
    Write-Host "PULL_OK $local"
}
foreach ($n in 'enc', 'dec', 'wrong') { Pull-File "/root/axicrypt/$n.$ext" "$out\board_$n.$ext" }
& $py "$final\pc\crypt_demo.py" show "$out\plain.$ext" "$out\board_enc.$ext" "$out\board_dec.$ext" "$out\board_wrong.$ext"