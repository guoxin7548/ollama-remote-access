# 注册计划任务「Ollama入口守护」：登录后 30 秒 + 每 5 分钟自检
# 普通用户权限即可，不需要管理员
# 本文件必须保存为 UTF-8 with BOM，否则 PowerShell 5.1 解析中文会失败
$d = $PSScriptRoot
if (-not $d) { $d = Split-Path -Parent $MyInvocation.MyCommand.Path }
$script = Join-Path $d 'watchdog.ps1'
if (-not (Test-Path -LiteralPath $script)) { throw "找不到 $script" }

$exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$user = "$env:USERDOMAIN\$env:USERNAME"

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

$logon = New-ScheduledTaskTrigger -AtLogOn -User $user
$logon.Delay = 'PT30S'

$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).Date `
    -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)

$action = New-ScheduledTaskAction -Execute $exe `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""

Register-ScheduledTask -TaskName 'Ollama入口守护' -Action $action -Trigger @($logon, $repeat) `
    -Settings $settings -Force `
    -Description '登录后与每5分钟自检：Ollama / 令牌网关 / 外网隧道 缺什么补什么' | Out-Null

Write-Host '已注册计划任务：Ollama入口守护'
Write-Host '立刻自检一次： Start-ScheduledTask -TaskName "Ollama入口守护"'
