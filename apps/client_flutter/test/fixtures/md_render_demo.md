---
title: Markdown 渲染特性演示
aliases:
  - MD 渲染测试
  - Obsidian vs VSCode
tags:
  - markdown
  - obsidian
  - vscode
created: 2026-12-10
status: 草稿
---

# Markdown 渲染特性演示

这是一份**用来看效果**的文件：把它分别用 Obsidian 和 VSCode（`Ctrl+Shift+V` 打开预览）渲染一遍，就能直观看出两者在哪些语法上一致、哪些只认其中一家。

图例约定：

- 🟢 **双端一致** —— Obsidian 阅读视图和 VSCode 内置预览都能正确渲染
- 🟡 **需要扩展或配置** —— 默认可能是纯文本，装插件/改设置后才行
- 🔴 **仅 Obsidian** —— VSCode 里会原样显示为纯文本

> 注意：不同版本的 Obsidian、VSCode 以及各自装的插件组合，表现会略有差异。下面标注的是"默认开箱"的常见情况，遇到不一致时以你本机的实际效果为准。

---

## 1. 标题层级 🟢

# 一级标题 H1

## 二级标题 H2

### 三级标题 H3

#### 四级标题 H4

##### 五级标题 H5

###### 六级标题 H6

两端都会自动生成大纲（VSCode 在左侧"大纲"面板，Obsidian 在右侧"大纲"核心插件），也可以点击上面的大纲跳转。

---

## 2. 文本样式 🟢

**粗体**、*斜体*、***粗斜体***、~~删除线~~、`行内代码`。

组合使用：**粗体里嵌 *斜体* 再嵌 `代码`** 也能正常工作。

### 2.1 扩展样式

🟡 Obsidian 原生支持高亮：==这是一段高亮文字==。VSCode 默认不认，显示为 `==这是一段高亮文字==`。

🟢 HTML 标签两端都认，可以补足语法缺口：

- 下划线：<u>这句有下划线</u>
- 上标：E = mc<sup>2</sup>
- 下标：H<sub>2</sub>O
- 键盘键：按 <kbd>Ctrl</kbd> + <kbd>Shift</kbd> + <kbd>V</kbd> 打开预览
- 强制换行：第一行<br>第二行
- 文字颜色：<span style="color:#d9534f">红色文字（两端都能显示，但 Obsidian 阅读视图对外链样式支持较好）</span>

注意：HTML 标签在**表格单元格里**有时会被解析器吞掉，这一点两端表现不完全相同。

---

## 3. 列表 🟢

### 3.1 无序列表与嵌套

- 第一层
  - 第二层
    - 第三层
- 回到第一层

### 3.2 有序列表

1. 第一步
2. 第二步
   1. 子步骤 A
   2. 子步骤 B
3. 第三步

### 3.3 任务列表

- [x] 已完成的任务
- [ ] 未完成的任务
  - [x] 子任务也可以打勾
- [ ] 再一条

> Obsidian 里点击方框就能直接勾选并写回文件；VSCode 预览里是只读的，要改得回到源码。

### 3.4 定义式写法（非标准）

🟡 术语
: 解释文字（部分扩展支持"定义列表"，Obsidian 与 VSCode 默认都不渲染，会显示成普通段落 + 冒号）

---

## 4. 表格与对齐 🟢

| 特性 | Obsidian | VSCode | 备注 |
| :--- | :---: | :---: | ---: |
| 左对齐 | 支持 | 支持 | 语法 `:---` |
| 居中对齐 | 支持 | 支持 | 语法 `:---:` |
| 右对齐 | 支持 | 支持 | 语法 `---:` |
| 单元格内换行 | 用 `<br>` | 用 `<br>` | 不支持真实换行 |

| 项目 | 数量 | 单价 | 小计 |
| --- | ---: | ---: | ---: |
| 键盘 | 1 | 399.00 | 399.00 |
| 显示器 | 2 | 1299.00 | 2598.00 |
| **合计** | | | **2997.00** |

---

## 5. 代码块 🟢

行内代码：`npm run build`。

带语言高亮的围栏代码块：

```javascript
// 支持语法高亮与行号（行号需在设置里打开）
const renderers = ["obsidian", "vscode"];

for (const name of renderers) {
  console.log(`正在渲染：${name}`);
}
```

```python
def fib(n: int) -> int:
    a, b = 0, 1
    for _ in range(n):
        a, b = b, a + b
    return a
```

```bash
# 命令行片段
git add . && git commit -m "docs: 更新渲染演示"
```

纯文本围栏（不做高亮）：

```
没有语言标记时，两端都按等宽字体原样显示
    缩进和空格都会保留
```

> Obsidian 用 Prism.js 高亮，VSCode 用自带的高亮主题；同一段代码的配色会不一样，但都能正确着色。

---

## 6. 引用与 Callout

### 6.1 普通引用 🟢

> 这是一段普通引用。
> 可以跨行，
> 也可以嵌套列表：
>
> - 引用里的列表项
> - 另一项

### 6.2 Callout 提示框

🔴 Obsidian 原生支持，十来种类型：

> [!note] 普通提示
> 这是一条 note 类型的提示框。

> [!tip] 技巧
> 用 `> [!tip]-` 加一个减号，默认折叠。

> [!warning] 注意
> 这条是 warning，图标是黄色三角。

> [!danger] 危险
> 删除操作前务必确认。

> [!example] 示例
> 常用类型还有：`info`、`todo`、`success`、`question`、`failure`、`bug`、`quote`。

> [!abstract]- 点击展开（折叠状态）
> 这是一条默认收起的 callout，点标题才会展开。这个折叠能力是 Obsidian 独有的。

🟡 VSCode 默认把这些当成普通引用块渲染，`[!note]` 会原样显示出来。装了 **Markdown Preview Enhanced** 之类的扩展后可以还原成提示框样式。

### 6.3 引用嵌套

> 第一层引用
> > 第二层引用
> >
> > > 第三层引用

---

## 7. 链接与嵌入

### 7.1 标准链接 🟢

- 行内链接：[Obsidian 官网](https://obsidian.md)
- 带标题的链接：[VSCode 文档](https://code.visualstudio.com/docs "Visual Studio Code Docs")
- 自动链接：<https://commonmark.org>
- 裸链接（GFM 自动识别）：https://www.markdownguide.org
- 页内锚点：[跳到第 9 节](#9-数学公式)

### 7.2 Wiki 链接 🔴

这是 Obsidian 的招牌能力，VSCode 里会原样显示成 `[[笔记名]]`：

- 指向另一篇笔记：[[我的另一篇笔记]]
- 带显示别名：[[我的另一篇笔记|点这里看]]
- 指向当前文件的某个标题：[[#1. 标题层级]]
- 指向另一个文件里的标题：[[我的另一篇笔记#某个小节]]
- 嵌入整篇笔记：![[我的另一篇笔记]]
- 块引用（指向某个段落）：![[我的另一篇笔记#^abc123]]

> 块引用需要先在目标段落末尾加上 `^abc123` 这样的块 ID，鼠标悬停在段落上时可以复制。

### 7.3 图片嵌入

🟢 标准写法（两端都认）：

```markdown
![替代文字](./assets/demo.png)
```

🟡 控制尺寸要用 HTML：

```html
<img src="./assets/demo.png" width="320" alt="示例图">
```

🔴 Obsidian 的图片语法更短，还能直接用管道符指定宽度：

```markdown
![[demo.png]]
![[demo.png|320]]
```

### 7.4 PDF 与音频嵌入 🔴

Obsidian 支持直接嵌入本地 PDF、音频、视频（`![[手册.pdf#page=3]]`、`![[录音.mp3]]`），VSCode 预览里只能显示为链接。

---

## 8. 脚注 🟢

正文里写一个脚注标记[^1]，再写第二个[^note]，两端都会在文末生成脚注区，编号自动排序。

[^1]: 这是第一条脚注的内容，可以写很长，也可以包含 `行内代码`。
[^note]: 这是具名脚注，源码里用 `[^note]` 标记，方便和数字脚注区分。

---

## 9. 数学公式 🟢

行内公式：当 $a \ne 0$ 时，方程 $ax^2 + bx + c = 0$ 的两个根为 $x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}$。

独立公式块：

$$
\begin{aligned}
\nabla \cdot \mathbf{E} &= \frac{\rho}{\varepsilon_0} \\
\nabla \cdot \mathbf{B} &= 0 \\
\nabla \times \mathbf{E} &= -\frac{\partial \mathbf{B}}{\partial t} \\
\nabla \times \mathbf{B} &= \mu_0 \mathbf{J} + \mu_0 \varepsilon_0 \frac{\partial \mathbf{E}}{\partial t}
\end{aligned}
$$

矩阵与分段函数：

$$
f(x) =
\begin{cases}
x^2, & x \ge 0 \\
-x, & x < 0
\end{cases}
\qquad
A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}
$$

> Obsidian 用 MathJax，VSCode 内置预览用 KaTeX。大部分语法一致，个别宏包（如 `\ce{}` 化学式、`\pu{}` 单位）只有一方认得，需要时再单独验证。

---

## 10. 图表 Mermaid 🟡

🟡 Obsidian 原生渲染 Mermaid。VSCode 较新版本的内置预览已支持 Mermaid，老版本或某些分支需要装 **Markdown Preview Mermaid Support** 扩展。

```mermaid
flowchart LR
    A[草稿 .md] --> B{哪个渲染器?}
    B -->|Obsidian| C[阅读视图]
    B -->|VSCode| D[Ctrl+Shift+V 预览]
    C --> E[导出 PDF / 发布]
    D --> F[继续编码]
```

```mermaid
sequenceDiagram
    participant U as 用户
    participant M as Markdown 文件
    participant R as 渲染器
    U->>M: 编写内容
    M->>R: 解析
    R-->>U: 输出排版结果
```

> 时序图、甘特图、类图、状态图都能用，语法细节以 Mermaid 官方文档为准；不同渲染器的 Mermaid 版本不同，太新的语法可能只在一端生效。

---

## 11. 分隔线与注释

### 11.1 分隔线 🟢

下面三条写法效果相同：

---

***

___

### 11.2 注释 🔴

Obsidian 用百分号包裹的内容在阅读视图里会被隐藏：%%这段文字在 Obsidian 里看不见，但源码里还在%%。VSCode 会把它当普通文字显示出来。

🟢 通用做法是用 HTML 注释，两端都不显示：<!-- 这是一条 HTML 注释，任何渲染器都不会显示 -->

---

## 12. 两端专属能力对比

### 12.1 Obsidian 独有

| 能力 | 说明 |
| --- | --- |
| Wiki 链接 `[[ ]]` | 笔记间的双向链接，自动补全、自动改名 |
| 反向链接面板 | 看有哪些笔记引用了当前笔记 |
| Callout 提示框 | 十几种语义化提示样式，支持折叠 |
| 块引用 `^id` | 精确引用另一个文件里的某一段 |
| 标签 `#tag` | 正文里写标签，可在全局检索、图谱里聚合 |
| 属性 / Frontmatter 面板 | YAML 元数据在顶部可视化成表单 |
| 图谱视图 | 把笔记之间的关系画成网络图 |
| Canvas / Bases | 无限画布、数据库视图（较新版本） |
| 本地文件嵌入 | 图片、PDF、音频、视频混排 |
| 模板与日记 | 核心插件，变量替换 |

### 12.2 VSCode 独有或更强

| 能力 | 说明 |
| --- | --- |
| 与代码仓库同源 | 同一个工作区里改代码和改文档，Git 差异一目了然 |
| 大纲 / 面包屑 | 大文档里快速定位标题层级 |
| 多光标、正则替换 | 批量改文档比 Obsidian 顺手 |
| 扩展生态 | Markdown All in One、Markdown Preview Enhanced、Paste Image 等 |
| 导出链路 | 配合 Pandoc 扩展直接转 Word / LaTeX / PDF |
| 预览与源码同屏 | 分栏滚动同步，改一处看一处 |

### 12.3 都能用但要注意的坑

- **表格里不能写真实换行**，两端都只认 `<br>`。
- **HTML 与 Markdown 混写**时，块级 HTML 前后的空行会影响解析，两端对空行的容忍度略有差别。
- **中文锚点跳转**：标题里有空格、标点、数字时，锚点规则在两端不完全一致，跨文件跳转容易失效。
- **Frontmatter 里写复杂 YAML**（多行字符串、嵌套数组）：Obsidian 会解析成属性面板，VSCode 只当普通文本块显示，写错了也没提示。

---

## 13. 怎么用这份文件

1. 用 Obsidian 打开所在文件夹，切到阅读视图（`Ctrl+E`），对照图例看 🔴 的部分是否生效。
2. 用 VSCode 打开同一文件，按 `Ctrl+Shift+V` 开预览，重点看 Wiki 链接、Callout、高亮这三处——它们会退化成纯文本。
3. 需要跨端通用时，优先用 🟢 标记的语法，并且把 Obsidian 专属能力集中放在单独的小节里，降级时损失最小。
4. 想补齐 VSCode 的短板，装 **Markdown Preview Enhanced**（Callout、脚注、数学、Mermaid 一次到位）；想补齐 Obsidian 的短板，用社区插件 **Editing Toolbar**、**Dataview** 之类。

---

*文件结束。改这份文件本身也是练习：随便挑一段，换种写法，两端各看一遍，比读文档快。*
