# 幂等自检：登录后与每 5 分钟运行一次，谁不在就拉谁
# 不依赖常驻进程：任何一环被杀掉，下一轮自检自己补回来
# 注意：本文件必须保存为「UTF-8 with BOM」，否则 Windows PowerShell 5.1 会把中文按 ANSI 读而解析失败
$ErrorActionPreference = 'SilentlyContinue'
$d = $PSScriptRoot
if (-not $d) { $d = Split-Path -Parent $MyInvocation.MyCommand.Path }
Set-Location $d
$log = Join-Path $d 'watchdog.log'

function Say($m) {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" -Encoding UTF8
}

function Find-Exe($names, $verifyArg, $pattern) {
    foreach ($n in $names) {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c -and $c.Source -and $c.Source -notlike '*WindowsApps*') {
            try {
                $v = & $c.Source $verifyArg 2>&1
                if ("$v" -match $pattern) { return $c.Source }
            } catch { }
        }
    }
    return $null
}

# 0. 令牌缺失就生成（64 位十六进制）
$tokenFile = Join-Path $d 'token.txt'
if (-not (Test-Path $tokenFile)) {
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object 'System.Byte[]' 32
    $rng.GetBytes($bytes)
    (($bytes | ForEach-Object { $_.ToString('x2') }) -join '') | Set-Content -LiteralPath $tokenFile -Encoding ASCII -NoNewline
    Say '已生成新令牌 token.txt'
}

# 1. Ollama
$ollamaUp = Test-NetConnection -ComputerName 127.0.0.1 -Port 11434 -InformationLevel Quiet -WarningAction SilentlyContinue
if (-not $ollamaUp) {
    $app = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama app.exe'),
        (Join-Path $env:ProgramFiles 'Ollama\ollama app.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($app) {
        Start-Process -FilePath $app
        Say 'Ollama 未运行，已拉起'
        Start-Sleep -Seconds 8
    } else {
        Say '未找到 Ollama，请先安装'
    }
}

# 2. 网关
if (-not (Get-NetTCPConnection -LocalPort 11500 -State Listen -ErrorAction SilentlyContinue)) {
    $py = Find-Exe @('python', 'python3') '--version' 'Python 3'
    if ($py) {
        $gateway = Join-Path $d 'gateway.py'
        Start-Process -FilePath $py -ArgumentList "`"$gateway`"" -WorkingDirectory $d `
            -WindowStyle Hidden `
            -RedirectStandardOutput (Join-Path $d 'gateway.out') `
            -RedirectStandardError (Join-Path $d 'gateway.err')
        Start-Sleep -Seconds 4
        if (Get-NetTCPConnection -LocalPort 11500 -State Listen -ErrorAction SilentlyContinue) { Say '网关已启动' }
        else { Say '网关启动失败，见 gateway.err' }
    } else {
        Say '找不到 Python 3，网关无法启动'
    }
}

# 3. 隧道
$ltProc = Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like '*lt.js*' }
if (-not $ltProc) {
    $node = Find-Exe @('node') '-v' '^v\d'
    $lt = Join-Path $d 'node_modules\localtunnel\bin\lt.js'
    if ($node -and (Test-Path -LiteralPath $lt)) {
        $sub = ''
        $subFile = Join-Path $d 'sub.txt'
        if (Test-Path -LiteralPath $subFile) { $sub = (Get-Content -LiteralPath $subFile -Raw).Trim() }
        $ltArgs = @($lt, '--port', '11500')
        if ($sub) { $ltArgs += @('--subdomain', $sub) }

        $out = Join-Path $d 'lt.out'
        Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
        Start-Process -FilePath $node -ArgumentList $ltArgs -WorkingDirectory $d -WindowStyle Hidden `
            -RedirectStandardOutput $out -RedirectStandardError (Join-Path $d 'lt.err') | Out-Null

        for ($i = 0; $i -lt 40; $i++) {
            Start-Sleep -Seconds 1
            if (Test-Path -LiteralPath $out) {
                $m = [regex]::Match((Get-Content -LiteralPath $out -Raw -ErrorAction SilentlyContinue), 'https://[A-Za-z0-9\.\-]+\.loca\.lt')
                if ($m.Success) {
                    Set-Content -LiteralPath (Join-Path $d '当前地址.txt') -Value $m.Value -Encoding UTF8
                    Say "隧道已启动 $($m.Value)"
                    break
                }
            }
        }
    } else {
        Say '找不到 node 或 localtunnel（先 npm install localtunnel）'
    }
}
