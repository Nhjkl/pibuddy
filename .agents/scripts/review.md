---
title: Review 改动
desc: 让 AI 以 file:line 形式 review 当前未提交的改动,只给问题清单不动代码
---
请 review 当前仓库未提交的改动(先 git status + git diff),重点看:
1. chat_controller.dart 的 SSE 状态同步与 pendingQ 排队是否有竞态;
2. 布局/滚动几何是否都在 addPostFrameCallback 里读取;
3. 新增颜色/圆角是否写死而没走 app/lib/tokens.dart 的 T.*。
输出 file:line 级问题清单(严重度 + 原因 + 建议),不要直接改代码。
