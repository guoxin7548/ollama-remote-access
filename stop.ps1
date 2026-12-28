# 关闭对外入口：先停计划任务（否则 5 分钟后会被拉起来），再停进程
# 本文件必须保存为 UTF-8 with BOM
$d = $PSScriptRoot
if (-not $d) { $d = Split-Path -Parent $MyInvocation.MyCommand.Path }

$task = Get-ScheduledTask -TaskName 'Ollama入口守护' -ErrorAction SilentlyContinue
if ($task) {
    Stop-ScheduledTask -TaskName 'Ollama入口守护' -ErrorAction SilentlyContinue
    $task | Disable-ScheduledTask | Out-Null
    Write-Host '已停用计划任务：Ollama入口守护'
} else {
    Write-Host '计划任务不存在'
}

Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
    Where-Object { $_.CommandLine -like '*lt.js*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host "已停止隧道进程 $($_.ProcessId)" }

$conn = Get-NetTCPConnection -LocalPort 11500 -State Listen -ErrorAction SilentlyContinue
if ($conn) {
    $conn | Select-Object -ExpandProperty OwningProcess -Unique | ForEach-Object {
        Stop-Process -Id $_ -Force
        Write-Host "已停止网关进程 $_"
    }
} else {
    Write-Host '网关未在运行'
}

Start-Sleep -Seconds 2
if (Get-NetTCPConnection -LocalPort 11500 -State Listen -ErrorAction SilentlyContinue) {
    Write-Host '警告：11500 仍在监听'
} else {
    Write-Host '11500 已关闭，公网入口不可用。恢复：Enable-ScheduledTask -TaskName "Ollama入口守护"'
}
