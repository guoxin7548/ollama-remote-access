# AGENTS.md — 如何给这台 Ollama 派任务

本文件是给**在别的机器上运行的 AI Agent** 读的。读它就是全部，不需要额外上下文。

## 一分钟认知

这里提供的是一台个人 Windows 笔记本上的 Ollama，**只有 CPU，只装了一个 3B 模型**。
它不是一个通用大脑，而是一个**廉价、可丢弃的执行层**：适合把“想清楚但不想花大模型额度”的活丢过来批量跑，产出回来还要你自己验收。

把分工记成一句话：**你做决策与验收，它做重复与初稿。**

## 连接信息

| 项 | 值 |
|---|---|
| 服务地址 | 由使用方私下提供（形如 `https://xxxx.loca.lt`） |
| 令牌 | 由使用方私下提供（64 位十六进制） |
| OpenAI 兼容 base_url | `<服务地址>/v1` |
| 当前模型 | 先调 `/api/tags` 查，不要背下来（当前是 `qwen2.5-coder:3b`） |

每个请求固定两个头，缺一个都不行：

```
Authorization: Bearer <令牌>
Bypass-Tunnel-Reminder: true
```

## 适合派的任务（成功率高的）

- 代码：单个函数/类的草稿、片段改写、模式替换、正则表达式、命令行拼装
- 测试：为给定函数生成边界用例骨架、造测试数据、写断言清单
- 文本：摘要、改写、语气转换、字段抽取（输入≤2000 字）
- 判断：把大批小条目做“是/否/分类”初筛，规则写清楚，让它逐条判
- 运维：日志片段归因初筛、报错信息解释、配置项逐条说明

## 不要派的任务（大概率白跑）

- 需要最新知识或联网事实的（它不联网）
- 跨多文件、需要全局架构判断的
- 要求高准确率、不允许错的结论（它会产生看似合理的错）
- 超长上下文（3B 模型的窗口和注意力都有限，输入卡在 2000 字内）
- 涉及客户资料、未公开方案、个人信息的内容（流量经过第三方中继）

## 派单模板（照抄，改内容就行）

```
角色：你是 <具体角色，如 Python 代码审阅者>
任务：<一句话，只做一件事>
输入：<原文，≤2000 字>
输出：<严格格式，如：仅输出 JSON，字段 name/risk/reason>
约束：不要解释过程；不确定就输出 {"uncertain": true}
验收：<你会怎么检查这个输出>
```

一次只派一件事。把三个任务塞进一个 prompt，它会把三件事都做一半。

## 调用规范（这些不是建议，是必要条件）

1. **必须 `stream: true`**。中继对单请求有约 120 秒静默超时，非流式长请求一定被掐成 502。
2. **读超时设到 180 秒**，逐 chunk 接收；不要设 30 秒就判死，冷启动就要 3 秒。
3. **并发不超过 2**。收到 `429` 是保护，退避 5–10 秒重试，不要连环重试。
4. **失败只重试 1 次**。仍失败就换大模型或跳过，不要反复灌。
5. **断连即取消**：你超时断开，服务端会停止生成，这是设计，不是故障。

最小可用调用：

```bash
curl -sN --max-time 180 \
  -H "Bypass-Tunnel-Reminder: true" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen2.5-coder:3b","prompt":"...","stream":true,"options":{"num_predict":256}}' \
  "$BASE/api/generate"
```

`num_predict` 一定要给上限（建议 128–512）。不给上限，它会写得很长，CPU 上要等很久。

Python 方式（OpenAI SDK）：

```python
from openai import OpenAI
client = OpenAI(base_url=f"{BASE}/v1", api_key=TOKEN,
                default_headers={"Bypass-Tunnel-Reminder": "true"})
resp = client.chat.completions.create(
    model="qwen2.5-coder:3b",
    messages=[{"role": "user", "content": TASK}],
    stream=True, timeout=180,
)
```

## 结果回传格式（给别人接手时用）

```
【任务】一句话
【模型与命令】qwen2.5-coder:3b / 实际使用的请求体要点
【原始输出】原样贴，不润色、不补全
【自检】语法/编译/断言是否通过，通过了几条
【结论】可用 / 需修 / 废弃，以及原因
```

没拿到真实输出就写“未取得”，不要用推测填。

## 质量闸门（最重要的一条）

**本地小模型的输出一律当作草稿。** 回来必须过一道你自己的闸：

- 代码：能编译/能跑测试才算数
- 事实：要么可核对，要么标为未核实
- 分类：抽样 10 条人工看一眼准确率

把闸门省掉，“便宜”会变成返工。

## 状态码速查

| 码 | 含义 | 动作 |
|---|---|---|
| 200 | 正常 | 消费流 |
| 401 | 令牌缺失/错误 | 检查 `Bearer ` 后有没有空格、令牌有没有多余换行 |
| 429 | 并发已满 | 退避 5–10 秒重试 |
| 502 | 机器或隧道不在线 | 重试 2 次，仍不行就判定暂时离线（它不是服务器，机器会睡） |

## 访问不了 github.com 时（重要）

本仓库维护者在国内网络下实测：`github.com` 与 `raw.githubusercontent.com` 直连均超时（即便强制指定 GitHub 真实 IP 也超时，属于链路阻断，不是 DNS 问题）。

以下镜像经实测可用，**只读**：

- 单文件（首选）：`https://gh-proxy.com/https://raw.githubusercontent.com/guoxin7548/ollama-remote-access/main/AGENTS.md`
- 单文件（备用）：`https://ghproxy.net/https://raw.githubusercontent.com/guoxin7548/ollama-remote-access/main/AGENTS.md`
- 仓库网页：`https://gh-proxy.com/https://github.com/guoxin7548/ollama-remote-access`

把路径尾部换成你需要读的文件名即可（如 `README.md`、`SETUP-Windows.md`）。

注意：`cdn.jsdelivr.net` 系列在大陆会把请求 301 跳回 `raw.githubusercontent.com`，本机无法使用，已从推荐列表移除。

这些镜像只用于**读**。写入与提交请走正常 API 或由维护者操作。

## 三条红线

1. 不要把令牌写进代码、日志、仓库、截图。
2. 不要把敏感数据发给它：流量过第三方中继。
3. 不要把它的输出当唯一事实源。
