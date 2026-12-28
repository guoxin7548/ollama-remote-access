# Windows 部署指南

## 前提

- Windows 10/11，普通用户权限即可（不需要管理员）。
- 已安装 [Ollama](https://ollama.com/download)，并且 `ollama pull` 了至少一个模型。
- 已安装 Python 3（用于跑网关；没有的话用 Ollama 自带的运行时也可以）。
- 已安装 Node.js（用于 localtunnel 客户端）。

## 步骤

### 1. 放文件

把仓库文件放到一个固定目录，例如 `C:\Users\<你>\ollama-gateway`。路径里不要有中文和空格，后面脚本要靠相对路径找文件。

### 2. 装隧道客户端

```powershell
cd C:\Users\<你>\ollama-gateway
npm install localtunnel
```

### 3. 令牌

```powershell
# 生成一个 64 位十六进制令牌（也可以让 watchdog.ps1 自动生成）
-join ((1..32) | ForEach-Object { '{0:x2}' -f (Get-Random -Max 256) }) | Set-Content token.txt -Encoding ASCII -NoNewline
```

`token.txt` 不要提交到任何仓库，`.gitignore` 已经排除。要换令牌：改这个文件，然后重启网关（自检脚本会在下一轮把网关换成新令牌）。

### 4. 固定子域名（可选）

```powershell
"your-name-ollama-abc123" | Set-Content sub.txt -Encoding ASCII -NoNewline
```

子域名被占用时会退回随机名，实际地址以脚本写入的 `当前地址.txt` 为准。

### 5. 注册自启

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

它会创建计划任务「Ollama入口守护」：登录后 30 秒跑一次，之后每 5 分钟跑一次，不限运行时长，电池供电也运行。

立即自检一次，不用等重启：

```powershell
Start-ScheduledTask -TaskName 'Ollama入口守护'
Get-Content .\watchdog.log -Tail 5
Get-Content .\当前地址.txt
```

### 6. 验证

```powershell
$t = Get-Content .\token.txt -Raw
$b = Get-Content .\当前地址.txt -Raw
# 401：不带令牌必须被拦
curl.exe -s -o NUL -w "%{http_code}`n" -H "Bypass-Tunnel-Reminder: true" "$b/api/tags"
# 200：带令牌列模型
curl.exe -s -w "`n%{http_code}`n" -H "Bypass-Tunnel-Reminder: true" -H "Authorization: Bearer $t" "$b/api/tags"
```

## 常用操作

| 目的 | 命令 |
|---|---|
| 看状态 | `Get-NetTCPConnection -LocalPort 11500 -State Listen`；`Get-Content 当前地址.txt` |
| 看日志 | `watchdog.log`（自检动作）、`gateway.log`（每请求 done/aborted/429/401） |
| 立刻自检 | `Start-ScheduledTask -TaskName 'Ollama入口守护'` |
| 关闭入口 | `powershell -ExecutionPolicy Bypass -File .\stop.ps1` |
| 恢复入口 | `Enable-ScheduledTask -TaskName 'Ollama入口守护'`，再 `Start-ScheduledTask -TaskName 'Ollama入口守护'` |
| 换令牌 | 改 `token.txt` → 停掉 11500 进程 → 立即自检 |

## 排错

**公网 502，但本机 `curl 127.0.0.1:11500` 正常**
隧道客户端死了。看 `Get-CimInstance Win32_Process -Filter "Name='node.exe'"` 里有没有 `lt.js`；没有就等下一轮自检，或手动 `Start-ScheduledTask`。

**脚本静默退出、什么日志都没有**
PowerShell 5.1 会把无 BOM 的 UTF-8 中文脚本按 ANSI 读，中文字符串变成乱码导致解析失败。保存 `.ps1` 时用「UTF-8 with BOM」。

**报 “Python was not found”**
`Get-Command python` 命中了 Microsoft Store 的占位符。`watchdog.ps1` 已排除 `WindowsApps` 路径并验证 `python --version` 输出，若还失败就显式装一个真正的 Python。

**POST 请求没有响应**
旧版网关会重复发 `Content-Length`。当前版本丢弃客户端自带的 `Content-Length`，按实际 body 长度重写。

**生成很慢、之后所有请求都卡住**
这正是当初加并发上限和断连取消的原因。看 `gateway.log` 里有没有大量 `aborted`；确认客户端用了 `stream: true` 并在超时后主动断开。
