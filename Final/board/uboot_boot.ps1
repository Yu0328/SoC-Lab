# 板子已開機登入時：自動 reboot → 在 U-Boot 停用 HDMI 節點（只改記憶體）→ 開機 → 登入。PuTTY 要先關
#   powershell -File board\uboot_boot.ps1
# reboot -> catch U-Boot countdown -> disable /fpga-axi@0 in fdt (RAM only) -> boot -> login root/root
$p = New-Object System.IO.Ports.SerialPort 'COM11', 115200, 'None', 8, 'One'
$p.ReadBufferSize = 1MB
$p.Open()
function Send-Slow($t) { foreach ($ch in $t.ToCharArray()) { $p.Write([string]$ch); Start-Sleep -Milliseconds 5 } }
function Wait-For($pat, $sec) {
    $buf = ''; $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $sec) {
        $buf += $p.ReadExisting()
        if ($buf -match $pat) { return $buf }
        Start-Sleep -Milliseconds 50
    }
    throw "timeout waiting for $pat. got: $($buf.Substring([Math]::Max(0,$buf.Length-400)))"
}
try {
    Send-Slow "reboot`n"
    $null = Wait-For 'U-Boot' 90
    # spam spaces until prompt
    $buf = ''; $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt 20 -and $buf -notmatch '(?m)^\S*U-Boot\S*>|zynq-uboot>|=> ?$') {
        $p.Write(' '); Start-Sleep -Milliseconds 100; $buf += $p.ReadExisting()
    }
    if ($buf -notmatch 'U-Boot\S*>|zynq-uboot>|=>') { throw "no u-boot prompt: $buf" }
    Write-Host "(u-boot prompt)"
    Send-Slow "`n"; Start-Sleep 1; [void]$p.ReadExisting()
    foreach ($c in @('fatload mmc 0 0x10000000 image.ub', 'imxtract 0x10000000 fdt@1 0x11800000',
                     'fdt addr 0x11800000', 'fdt resize', 'fdt set /fpga-axi@0 status disabled')) {
        Send-Slow "$c`n"; Start-Sleep 3; Write-Host $p.ReadExisting()
    }
    Send-Slow "bootm 0x10000000 - 0x11800000`n"
    $null = Wait-For 'login:' 150
    Send-Slow "root`n"; $null = Wait-For 'assword' 15
    Send-Slow "root`n"; $null = Wait-For '#\s*$' 30
    Send-Slow "cat /proc/device-tree/fpga-axi@0/status; echo`n"; Start-Sleep 2
    Write-Host $p.ReadExisting()
    Write-Host "BOOT_OK"
} finally { $p.Close() }
