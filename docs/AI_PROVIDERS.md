# AI 提供方验证

## ChatGPT

OpenAI 的 SIWC 文档公开了本地个人开源应用和第三方客户端的 ChatGPT 计划用量授权流程。应采用官方注册方式和系统浏览器，Windows 桌面回调及 Android 实机回调都须用本应用验证。仅在真实账号同意后才能确定账号资格、可用模型和剩余额度。文档的 Responses 路径支持发送历史与流式响应，本地记忆由 Luna Control 自行选择和保存。结构化输出、图片及工具需以该授权路径和当时模型实测为准。

个人账号可以通过 ChatGPT 设置为应用配置用量及 credits 使用权限。Luna Control 不启用自动购买与 API Key 回退。在无可核实额度时，设置应显示未知。此分支已实现原生授权、刷新、账号切换、撤销、模型选择及流式文本。上线前需完成个人账号端到端验证；图片、结构化输出及工具的真实能力仍待验证。

[官方 Cookbook](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) · [Quickstart](https://developers.openai.com/siwc/quickstart) · [订阅用量](https://developers.openai.com/siwc/token-sharing-open-source) · [预览限制](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) · [用户用量管理](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites) · [注册细节](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)

## Grok

Grok 定价页列出个人 Plus 和更高等级的 API 权益与共享用量池。官方 API 文档列出 `grok-4.7`、图像输入和文本输出，并说明 Fast 型号的使用渠道有差别。公开 API 的模型能力、流式与 JSON 机制不能证明本应用使用某个个人账号登录后会获同样权限。订阅客户端的可用模型、额度耗尽、Android 和 Windows 的成功授权均需单独验证。

Hermes 的 MIT 代码和指南展示设备码端点、定期轮询和续期。设备码方案原则上无需回调监听器，但必须先确认 xAI 允许 Luna Control 以自己的客户端身份使用订阅推理。Hermes 指南记录订阅账号在认证后仍可能收到 403。额度上限、超额计费及第三方应用资格目前未核实，Grok 入口显示受阻。

[Grok 官方定价](https://grok.com/pricing) · [官方 Grok 4.7 版本说明](https://docs.x.ai/developers/release-notes?section=grok-47) · [官方 API 计费](https://docs.x.ai/developers/pricing) · [Hermes 设备码说明](https://github.com/NousResearch/hermes-agent/blob/main/website/docs/guides/xai-grok-oauth.md)

## 本地通信

手动模式保存本机消息，用户可预览即将复制的文本请求并导入回复。模拟流式回复明确标注为本地模拟。开发期间没有向任何外部 AI 发送请求，也没有发起付费推理。Dot、Slack 和 Gmail 自动接入待正式授权路径评估。
