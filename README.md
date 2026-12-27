# Agent Skills

个人沉淀的 Agent Skills 仓库，兼容 `npx skills`、Antigravity、Codex、Cursor 等支持 `SKILL.md` 规范的 AI 工具。

Personal collection of reusable Agent Skills following the `skills/<skill-name>/SKILL.md` layout.

## 快速安装 / Quick Install

```bash
# 安装本仓库中的指定 Skill（全局）
npx skills add Ira-Austen/agent-skills@domestic-linux-desktop -g -y

# 交互式选择安装本仓库中的 Skill
npx skills add Ira-Austen/agent-skills -g

# 更新已安装的 Skill
npx skills update
```

## Skill 目录 / Catalog

| Skill | 说明 | 路径 |
| :--- | :--- | :--- |
| [`domestic-linux-desktop`](skills/domestic-linux-desktop/SKILL.md) | 国产 Linux 桌面（银河麒麟 V10 SP1 / openKylin / 统信 UOS 20）适配、排障、构建与打包指南，包含 Windows 主力开发 + GitHub Actions CI（`debian:10` Xvfb 烟测与包体/GLIBC 门禁）工作流、专题参考与可复用脚本。 | `skills/domestic-linux-desktop/` |

## 仓库结构 / Layout

```text
agent-skills/
├── .github/workflows/validate-skills.yml   # 自动校验 frontmatter / 链接 / LF / bash -n
├── .gitattributes                          # 强制 Markdown / 脚本 / YAML 使用 LF 行尾
├── README.md
└── skills/
    └── <skill-name>/
        ├── SKILL.md                        # 必填：YAML frontmatter + 精简主指令
        ├── references/                     # 可选：按需加载的专题文档
        ├── scripts/                        # 可选：可复用脚本
        └── assets/                         # 可选：模板与资源文件
```

## 新增 Skill 规范

1. 在 `skills/<kebab-case-name>/` 下创建 `SKILL.md`，包含 YAML frontmatter（`name` 与目录名一致，`description` ≤ 1024 字符且不含尖括号）。
2. 将大段细节拆到 `references/`，可复用脚本放到 `scripts/`（保持纯 LF 行尾）。
3. 提交推送或发起 PR 后，GitHub Actions 会自动运行 frontmatter、相对链接、CRLF 与 `bash -n` 校验。
