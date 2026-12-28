# Ollama 远程接入（令牌网关 + 出向隧道 + 自愈）

把一台普通 Windows 笔记本上的 Ollama 变成一个**只认令牌**的远程推理端点：任何能发 HTTP 请求的 AI Agent、脚本或客户端都能调用。

不用公网 IP，不用在路由器上开端口，不需要管理员权限。

## 整体结构

```
外部 AI ──HTTPS──> 隧道边缘节点 ──出向长连接──> 本机 127.0.0.1:11500 令牌网关 ──> 127.0.0.1:11434 Ollama
```

- **11434 永不对外**：Ollama 只监听回环地址。
- **唯一对外点是带令牌的网关**：没有正确令牌一律 401，令牌错误与缺失同样处理。
- **传输方向是出向**：由本机主动连出去，因此不需要入向端口、不需要公网地址。

## 三条硬规则

1. `OLLAMA_HOST` 保持 `127.0.0.1:11434`，不要改成 `0.0.0.0`。
2. 对外只暴露网关端口 `11500`，且必须带令牌。
3. 令牌只私下转交，不写进公开仓库。本仓库只提供 `token.example.txt`。

## 调用方：一分钟上手

拿到「地址 + 令牌」后，每个请求必须带两个头：

| 头 | 值 |
|---|---|
| `Authorization` | `Bearer <令牌>` |
| `Bypass-Tunnel-Reminder` | `true` |

第二个头是 localtunnel 用的，用来跳过它面向浏览器的提示页；不带会被挡在提示页上。

```bash
BASE=https://<子域名>.loca.lt
TOKEN=<令牌>

# 列模型
curl -s -H "Bypass-Tunnel-Reminder: true" \
     -H "Authorization: Bearer $TOKEN" \
     $BASE/api/tags

# 生成：长任务必须 stream:true
curl -sN -H "Bypass-Tunnel-Reminder: true" \
     -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"model":"qwen2.5-coder:3b","prompt":"你好","stream":true}' \
     $BASE/api/generate
```

OpenAI 兼容客户端（LangChain、OpenAI SDK、各类 Agent 框架）：

```python
from openai import OpenAI
client = OpenAI(base_url="https://<子域名>.loca.lt/v1", api_key="<令牌>",
                default_headers={"Bypass-Tunnel-Reminder": "true"})
print(client.chat.completions.create(model="qwen2.5-coder:3b",
      messages=[{"role": "user", "content": "你好"}], stream=True).choices)
```

注意：SDK 走 `/v1` 时也要带上 `Bypass-Tunnel-Reminder`，否则会被中继的提示页拦住。

## 部署方

见 [SETUP-Windows.md](SETUP-Windows.md)。一句话版本：装好 Ollama → 放好 `token.txt` → 用 `install.ps1` 注册一个每 5 分钟自检的计划任务。

## 已验证的限制（都是实测结论）

1. **只有 CPU 推理**：3B 模型冷启动约 3 秒，短答 1 秒内返回；生成长文本会把 CPU 打满，几十秒到几分钟都可能。
2. **中继约 120 秒静默超时**：非流式请求在整个生成期间不发字节，超过约 120 秒会被中继掐断（表现为 502 或 Tunnel Unavailable）。10 秒以上的任务务必 `stream: true`。
3. **并发上限 2**：第三个并发请求直接返回 429。这是保护机制：早期没有上限时，排队请求把 Ollama 锁死过 2–5 分钟，连本机直连都超时。
4. **断连即取消**：客户端中途断开，网关会主动关闭上游连接，模型停止为无人接收的请求继续生成。
5. **第三方中继**：流量经过 loca.lt 的边缘节点。客户资料、未公开方案不要走这条路。
6. **非常驻**：机器休眠、关机、退出登录入口即消失；唤醒或重新登录后，最迟 5 分钟自动恢复。这是一台个人电脑，不是服务器。

## 文件

| 文件 | 作用 |
|---|---|
| `gateway.py` | 令牌网关。只监听 127.0.0.1:11500，无令牌 401，并发 2 以上 429，断连即取消上游 |
| `watchdog.ps1` | 幂等自检脚本：Ollama / 网关 / 隧道 谁不在拉谁，缺令牌自动生成 |
| `install.ps1` | 注册计划任务「Ollama入口守护」：登录后 30 秒 + 每 5 分钟 |
| `stop.ps1` | 停用计划任务并关闭进程，公网入口立即不可用 |
| `token.example.txt` | 令牌格式示例，真实令牌放 `token.txt` 且不入库 |
| `sub.txt` | 可选，固定子域名 |
| `.gitignore` | 排除令牌、日志、node_modules |

## 设计取舍：为什么不是长驻守护进程

最初的做法是一个 `while(true)` 的守护脚本，用 `Wait-Process` 等隧道子进程退出再重连。实际跑下来翻车了：子进程被外部杀掉、或者守护进程自己被系统回收时，重连循环会一起消失，隧道死了没人知道，公网全部 502。

现在改成「计划任务每 5 分钟查一次现状」，不依赖任何常驻进程活着。实测：手动杀掉隧道进程，同一轮自检内被拉起，公网恢复。
