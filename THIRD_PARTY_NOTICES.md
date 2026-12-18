# Third-Party Notices / 第三方说明

This repository contains original migration and documentation code only. It
does not vendor third-party source code. The workflow orchestrates or connects
to the following projects; their own licenses apply to them.

本仓库只包含原创的迁移脚本与文档，不内嵌第三方源代码。迁移流程会调用或连接
以下项目，它们分别适用各自的上游许可证。

## billion-context / acp-kernel

- billion-context: https://github.com/ranxianglei/billion-context
- acp-kernel: https://github.com/ranxianglei/acp-kernel
- License: MIT plus an additional attribution term in billion-context.

**Attribution:** This migration project uses billion-context (which includes
acp-kernel) and links to the upstream repositories above. Users of this project
should retain this attribution and the upstream license notices.

**中文署名：** 本迁移项目使用了 billion-context（其中包含 acp-kernel），并附上上述
上游仓库链接。使用本项目时应保留此署名及上游许可证声明。

## OpenAI Codex

- Repository: https://github.com/openai/codex
- Purpose: The Codex client whose custom provider configuration is migrated.
- License: See the upstream repository's LICENSE file.

## CC Switch

- Repository: https://github.com/farion1231/cc-switch
- Purpose: Local provider switch and API forwarding/protocol-translation gateway. The upstream may be OpenCode Go or another Agent/model API.
- License: See the upstream repository's LICENSE file.

## OpenCode

- Repository: https://github.com/anomalyco/opencode
- Service used in the example setup: OpenCode Go.
- Purpose: Upstream model service reached through CC Switch.
- License: See the upstream repository's LICENSE file.

## Runtime and platform tools

- Node.js: https://github.com/nodejs/node
- PowerShell: https://github.com/PowerShell/PowerShell

These are runtime prerequisites and are not bundled in this repository.

