# 把建好的檔案從筆電經 COM port 傳到板子的 /root/axicrypt/（板子要已登入、停在 shell；PuTTY 要先關）
#   powershell -File board\push.ps1 [COM11] [kernel 版本，預設 4.0.0]
# 用 board\serial_push.ps1 一個一個傳（會比對 md5）。執行檔先 gzip 再傳，比較快。
param([string]$Port = 'COM11', [string]$Kernel = '4.0.0')
$ErrorActionPreference = 'Stop'
$final = Split-Path $PSScriptRoot
$push = Join-Path $PSScriptRoot 'serial_push.ps1'
$tmp = Join-Path $env:TEMP 'axicrypt_push'
New-Item -ItemType Directory -Force $tmp | Out-Null
# 執行檔 gzip（Windows 沒有 gzip，用 .NET）
$src = Join-Path $final "build\$Kernel\axicrypt"
$in = [IO.File]::OpenRead($src); $out = [IO.File]::Create("$tmp\axicrypt.gz")
$gz = New-Object IO.Compression.GZipStream($out, [IO.Compression.CompressionMode]::Compress)
$in.CopyTo($gz); $gz.Close(); $in.Close()
$files = @(
    @("$final\build\axicrypt_pl.bin.gz",          '/root/axicrypt/axicrypt_pl.bin.gz'),
    @("$final\build\$Kernel\axicrypt_drv.ko",     '/root/axicrypt/axicrypt_drv.ko'),
    @("$tmp\axicrypt.gz",                         '/root/axicrypt/axicrypt.gz'),
    @("$final\board\pl_swap.sh",               '/root/axicrypt/pl_swap.sh'),
    @("$final\board\start.sh",                 '/root/axicrypt/start.sh'),
    @("$final\build\crypt\demo.ppm",          '/root/axicrypt/demo.ppm')
)
& (Join-Path $PSScriptRoot 'serial_run.ps1') 'mkdir -p /root/axicrypt'
foreach ($f in $files) { & $push $f[0] $f[1] $Port; if ($LASTEXITCODE) { exit 1 } }
& (Join-Path $PSScriptRoot 'serial_run.ps1') 'cd /root/axicrypt && gunzip -f axicrypt.gz && chmod +x axicrypt && ls -l'