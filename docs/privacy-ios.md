# 隐私政策 · Privacy Policy（iOS App）

最后更新 / Last updated: 2026-12-04

## 中文

**账本留在你的设备上。** 账本文件、备份、导入的账单和助手的记忆都存放在这台设备上。
开启 iCloud 或 Git 同步时，账本只存到你自己的 iCloud 账户或你自己填写的 Git 仓库，我们收不到。
App 没有广告、不做跟踪，也不收集使用统计。

**账本助手（AI）。** 只有你在助手里提问（或使用 AI 开账）时，才会把内容发给模型。第一次之前，
App 会说明发给谁、发什么，并请你同意；之后可以在“助手设置 → 数据授权”里撤回。发送的内容是：
你的问题、本次对话、助手为了回答而从账本里查到的片段（例如金额、账户、交易），以及你主动附上的文件。
不会发送整本账本、Git 凭据或本机路径。

- **内置模型**：请求经过我们运营的转发服务发给 DeepSeek（深度求索）的官方 API，由 DeepSeek 按其隐私政策处理。
  转发服务**不保存也不记录对话内容**，只为计算每月额度保存：一个随机生成的安装标识，或 Apple App Attest
  为这台设备上的本 App 生成的密钥标识（免费额度），或 App Store 订阅的原始交易号（订阅额度），以及对应每个月已用的金额。
  App Attest 只用来确认请求来自真实设备上的正版 App，不含任何个人信息。
- **你自己的 API Key**：请求直接从你的设备发给你选择的服务商（或你填写的地址），适用该服务的条款。我们收不到。

**购买。** 订阅通过 Apple 的 App Store 完成，我们收不到你的付款信息。转发服务会校验 Apple 签名的订阅凭证，
以确定额度。

**崩溃记录。** 崩溃报告只保存在本机（设置 → 诊断），不会自动上传；不含 API Key、金额或交易。

**删除。** 删除 App 会删除设备上的全部数据（iCloud 或 Git 里的账本在你自己的账户里，需要你自己删除）。
如需删除转发服务上的额度记录，请在 GitHub 仓库开 issue 并附上 App 里显示的安装标识或订阅信息。

**联系。** https://github.com/qiaoborui/beancount-ledger-web/issues

## English

**Your ledger stays on your device.** Ledger files, backups, imported statements and the assistant's
memory are stored on the device. With iCloud or Git sync on, the ledger goes only to your own iCloud
account or the Git repository you enter; we never receive it. The app has no ads, no tracking and no
usage analytics.

**The ledger assistant (AI).** Content is sent to a model only when you ask the assistant something
(or use AI setup). Before the first time, the app tells you who receives it and what is sent, and asks
for your consent; you can withdraw it under Assistant settings → Data consent. What is sent: your
question, the conversation, the excerpts of your ledger the assistant looked up to answer (such as
amounts, accounts and transactions), and files you attach. The whole ledger, Git credentials and
device paths are never sent.

- **Built-in model**: requests go through a relay we operate to DeepSeek's official API, which
  processes them under DeepSeek's privacy policy. The relay **does not store or log conversations**.
  To enforce the monthly allowance it keeps only a randomly generated install id or the id of a key
  Apple App Attest created for this app on your device (free tier), or the App Store subscription's
  original transaction id (subscribers), with the amount used each month. App Attest only confirms
  that requests come from the genuine app on a real device; it carries no personal information.
- **Your own API key**: requests go directly from your device to the provider (or address) you chose,
  under that service's terms. We never receive them.

**Purchases.** Subscriptions are handled by Apple through the App Store; we never receive payment
details. The relay checks Apple's signed subscription transaction to set your allowance.

**Crash reports.** Crash reports stay on the device (Settings → Diagnostics) and are never uploaded;
they contain no API key, amount or transaction.

**Deletion.** Deleting the app deletes all data on the device (a ledger in your iCloud or Git account
stays there for you to delete). To delete the relay's usage records, open an issue on the GitHub
repository with the install id or subscription details the app shows.

**Contact.** https://github.com/qiaoborui/beancount-ledger-web/issues
