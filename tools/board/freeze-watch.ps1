# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Watches the board from another PC during a test that may freeze it, and writes what it sees to two files:
#   freeze-watch-<time>-port.log       one line a second: this PC's time and whether the board's SSH port 22 answered
#   freeze-watch-<time>-driver.log     the GPU driver's readings, once a second over SSH: the board's time, then
#                                      bc250kmd_cli telemetry (clock, load, temperature, power, fan, VRAM)
# Every line is on the disk as soon as it is written, so a freeze loses nothing on this side. When the SSH session
# ends (a frozen board stops answering within about 6 s), the script writes that down and connects again every 5 s,
# so the start after the freeze is recorded as well. Ctrl+C stops it.
#
#   powershell -ExecutionPolicy Bypass -File freeze-watch.ps1 -Board <address> -User <account> [-Folder <folder>]
#
# The board needs its SSH server and the driver; the driver's readings need no administrator rights. With a
# password the script asks for it at each connection; with an SSH key it runs unattended. Windows PowerShell 5.1.
param(
    [Parameter(Mandatory)][string]$Board,
    [Parameter(Mandatory)][string]$User,
    [string]$Folder = (Get-Location).Path
)
$ErrorActionPreference = 'Stop'

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$portLog = Join-Path $Folder "freeze-watch-$stamp-port.log"
$driverLog = Join-Path $Folder "freeze-watch-$stamp-driver.log"

function Write-Line([string]$Path, [string]$Text) {    # one line, on the disk at once
    [IO.File]::AppendAllText($Path, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') $Text`n")
}

# What runs on the board: its own time, then the driver's readings, once a second until the session ends. The CLI's
# path has a space, so the command goes as -EncodedCommand and no shell on the way splits it.
$remote = @'
$ProgressPreference = 'SilentlyContinue'
$cli = 'C:\Program Files\amdgpu-wddm\tools\bc250kmd_cli.exe'
while ($true) {
    "board $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')"
    & $cli telemetry 1 2>&1
    Start-Sleep -Milliseconds 1000
}
'@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($remote))

# The port check, in its own job, so a hanging SSH session doesn't stop it. A TCP connection to port 22, not a ping:
# the board's firewall has every inbound ping rule off, and the SSH server's port is open already.
$port = Start-Job -ArgumentList $Board, $portLog -ScriptBlock {
    param($Board, $Path)
    while ($true) {
        $client = New-Object Net.Sockets.TcpClient
        try { $answer = $client.ConnectAsync($Board, 22).Wait(900) -and $client.Connected } catch { $answer = $false }
        finally { $client.Close() }
        $text = if ($answer) { 'answer' } else { 'NO ANSWER' }
        [IO.File]::AppendAllText($Path, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') $text`n")
        Start-Sleep -Milliseconds 1000
    }
}

Write-Host "Writing to $portLog"
Write-Host "and $driverLog"
Write-Host 'Ctrl+C stops.'
try {
    while ($true) {
        Write-Line $driverLog "ssh: connecting to $Board"
        & ssh.exe -o ServerAliveInterval=2 -o ServerAliveCountMax=3 -o ConnectTimeout=5 "$User@$Board" `
            "powershell -NoProfile -NonInteractive -EncodedCommand $encoded" 2>&1 | ForEach-Object {
            $line = [string]$_
            if ($line -and $line -notmatch '^(#< CLIXML|<Objs )') { Write-Line $driverLog $line }
        }
        Write-Line $driverLog "ssh: session ended, exit $LASTEXITCODE"
        Write-Host "$(Get-Date -Format 'HH:mm:ss') The SSH session ended. Connecting again in 5 s."
        Start-Sleep -Seconds 5
    }
} finally {
    Stop-Job $port
    Remove-Job $port
}
