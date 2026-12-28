#!/usr/bin/env python3
"""Ollama 令牌网关（TCP 级透明转发，带并发上限与断连取消）

设计要点：
1. 只监听 127.0.0.1:11500；没有正确令牌一律 401。
2. 上游数据收到即转发，流式响应能逐字到达客户端。
3. 客户端断开时立刻关闭上游连接，Ollama 不会继续为没人要的请求生成。
4. 并发上限 2，超出直接 429，避免请求排队堆成积压、把模型锁死几十分钟。
"""
import os
import select
import socket
import socketserver
import sys
import threading
import time

LISTEN = ("127.0.0.1", 11500)
UPSTREAM = ("127.0.0.1", 11434)
HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN_FILE = os.path.join(HERE, "token.txt")
LOG_FILE = os.path.join(HERE, "gateway.log")

MAX_INFLIGHT = 2
DROP_HEADERS = {"expect", "proxy-connection", "connection"}

_inflight = 0
_lock = threading.Lock()


def load_token():
    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        return f.read().strip()


TOKEN = load_token()


def log(msg):
    try:
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    except OSError:
        pass


def reply(client, status, payload, extra=""):
    body = payload.encode("utf-8")
    client.sendall(
        f"HTTP/1.1 {status}\r\nContent-Type: application/json\r\n"
        f"Content-Length: {len(body)}\r\nConnection: close\r\n{extra}\r\n".encode()
        + body
    )


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self._serve()
        except Exception as exc:
            import traceback
            log(f"ERROR {type(exc).__name__}: {exc}")
            log(traceback.format_exc().replace("\n", " | ")[:1500])

    def _serve(self):
        client = self.request
        client.settimeout(300)

        buf = b""
        while b"\r\n\r\n" not in buf:
            try:
                chunk = client.recv(4096)
            except (OSError, TimeoutError):
                return
            if not chunk:
                return
            buf += chunk
            if len(buf) > 65536:
                return

        head, rest = buf.split(b"\r\n\r\n", 1)
        lines = head.decode("latin-1").split("\r\n")
        try:
            method, path, _ = lines[0].split(" ", 2)
        except ValueError:
            return

        forwarded, content_length, authorized = [], 0, False
        for line in lines[1:]:
            if ":" not in line:
                continue
            key, val = line.split(":", 1)
            key, val = key.strip(), val.strip()
            low = key.lower()
            if low in DROP_HEADERS:
                continue
            if low == "content-length":
                try:
                    content_length = int(val)
                except ValueError:
                    content_length = 0
                continue  # 由下面按实际 body 重写
            if low == "host":
                continue  # 改写为上游地址
            if low == "authorization" and val.startswith("Bearer ") and val[7:].strip() == TOKEN:
                authorized = True
            if low == "x-api-key" and val.strip() == TOKEN:
                authorized = True
            forwarded.append((key, val))

        if not authorized:
            reply(client, "401 Unauthorized", '{"error":{"message":"unauthorized"}}')
            log(f"401 {method} {path}")
            return

        body = rest
        while len(body) < content_length:
            try:
                chunk = client.recv(min(65536, content_length - len(body)))
            except (OSError, TimeoutError):
                return
            if not chunk:
                break
            body += chunk
        if content_length:
            body = body[:content_length]

        global _inflight
        with _lock:
            if _inflight >= MAX_INFLIGHT:
                reply(client, "429 Too Many Requests",
                      '{"error":{"message":"busy: too many concurrent requests, retry shortly"}}')
                log(f"429 {method} {path}")
                return
            _inflight += 1

        try:
            self._relay(client, method, path, forwarded, body, content_length)
        finally:
            with _lock:
                _inflight -= 1

    def _relay(self, client, method, path, forwarded, body, content_length):
        out = [f"{method} {path} HTTP/1.1", f"Host: {UPSTREAM[0]}:{UPSTREAM[1]}"]
        for key, val in forwarded:
            out.append(f"{key}: {val}")
        out.append("Connection: close")
        if content_length:
            out.append(f"Content-Length: {len(body)}")
        raw = ("\r\n".join(out) + "\r\n\r\n").encode("latin-1") + body

        try:
            up = socket.create_connection(UPSTREAM, timeout=300)
        except OSError as exc:
            reply(client, "502 Bad Gateway",
                  '{"error":{"message":"upstream unreachable: %s"}}' % str(exc).replace('"', "'"))
            log(f"502 {method} {path}")
            return

        started = time.time()
        total = 0
        aborted = False
        try:
            up.sendall(raw)
            while True:
                readable, _, _ = select.select([up, client], [], [], 10)
                if client in readable:
                    # 客户端关闭时 recv 返回空，据此取消上游生成
                    try:
                        probe = client.recv(4096)
                    except OSError:
                        probe = b""
                    if not probe:
                        aborted = True
                        break
                if up in readable:
                    chunk = up.recv(65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    client.sendall(chunk)
        except OSError:
            pass
        finally:
            # close 让 Ollama 感知连接断开并停止生成
            try:
                up.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                up.close()
            except OSError:
                pass
            tag = "aborted" if aborted else "done"
            log(f"{tag} {method} {path} {total}B {int((time.time() - started) * 1000)}ms")


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    if not TOKEN:
        print("token.txt 为空，拒绝启动", flush=True)
        sys.exit(1)
    log("gateway start")
    Server(LISTEN, Handler).serve_forever()


if __name__ == "__main__":
    main()
