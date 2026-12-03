# 接口与角色

本地启动后在 /docs 查看带请求和响应模型的 OpenAPI。API 前缀为 /api，除注册、登录、刷新及短效签名图片外，HTTP 请求使用 Bearer access token。管理台登录后操作同一账号的留言和任务。

| 能力 | 路径 |
| --- | --- |
| 账号与令牌 | /auth/register、/auth/login、/auth/refresh、/auth/logout |
| 客户端首页 | GET /dashboard |
| 聊天与人工回复 | GET/POST /messages、POST /messages/{id}/retract、POST /admin/replies |
| 模拟回复 | POST /admin/mock-replies/{message_id} |
| 图片 | POST /attachments、DELETE /attachments/{id}、GET /api/media/{id}?signature=… |
| 任务和证明 | GET/POST /tasks、PUT /tasks/{id}、PATCH /tasks/{id}/status、POST /tasks/{id}/submissions |
| 管理台任务 | POST /admin/tasks、GET /admin/submissions、POST /admin/submissions/{id}/review |
| 加减积分 | POST /admin/points |
| 虚拟计时 | POST /timers、POST /timers/{id}/stop |
| 设备 | GET /devices、POST /devices/actions |
| 人格、设置和数据 | /persona、/settings、/history、/account/export、/account/chat、/account |
| 事件 | GET/POST /admin/events、POST /admin/events/{id}/retry |

连接 WebSocket /api/live 后，在五秒内发送包含 access_token 的 JSON。服务端发回 ready、changed 和 heartbeat。changed 表示 REST 数据已更新。令牌到期后客户端换取新令牌并重连。

消息和手动积分使用客户端请求标识 request_key 去重。任务审核按提交 ID 去重，同一任务只发放一次完成积分。图片链接有效期五分钟。

设备操作只记录真实或模拟的连接、断开、读电量。接口响应不能证明物理状态，设备记录也不包含控制指令。
