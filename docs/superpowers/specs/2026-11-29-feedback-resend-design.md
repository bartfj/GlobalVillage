# 反馈发送失败排查与重发（2026-11-29）

## 目标

反馈有时发送不成功：补排查信息，并提供用户可触发的重新发送（方案 B）。

## 设计

### 排查

- `DiagnosticUploader._deliver` 失败时写入诊断事件 `kind=report_upload`，message 含 `reportId` 与原因码（`http_500` / `network` / `auth_mismatch` / `base_url_mismatch` / `ack` 等），不落正文与 token。
- 待发送条目持久化 `lastError`、`lastAttemptAt`（文本队列与截图队列均支持；旧格式可读）。

### 重发

- 对话框 `queued`：主按钮「重试」→ `flush()`；次按钮「完成」。
- 侧栏「反馈问题」副标题「N 条待发送」；点击仍打开反馈对话框，对话框在有待发送时顶部提示并可一键重试全部。
- 截图因换号/换服卡住：失败原因记入 lastError；提供「丢弃待发送」清除卡住条目。

### 不变

- Hive 待发送队列；启动/回前台自动 `flush`；稳定 `reportId` 重试。
