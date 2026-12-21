"""MDiary MSI 建库（Python msilib，由 make-msi.ps1 调用）。

不用 WiX light：其 TempFileCollection 在高完整性进程里建带 ACE 的临时目录
需要被禁用的特权。msilib 走 FCI 直接打包 + COM 建表，无此问题。

安装语义：per-user 到 %LOCALAPPDATA%\\MDiary，开始菜单快捷方式，
全版本检测覆盖安装（含降级）；卸载不删用户数据目录。

安装界面：最小中文 UI（欢迎/进度/完成/维护/错误/取消），
双击安装可见进度与结果；已安装时双击进入维护对话框（修复/卸载）。

用法：python make_msi.py <发布目录> <输出msi> <四段版本号>
"""
import hashlib
import os
import sys
import uuid
import warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)

import msilib
from msilib import schema

pkg, msi, version4 = sys.argv[1], sys.argv[2], sys.argv[3]

UPGRADE_CODE = "{D4A7C2E1-3B9F-4E6A-9C1D-2B5E7F9A1C34}"


def comp_uuid(key):
    u = uuid.uuid5(uuid.NAMESPACE_URL, "MDiary:" + key)
    return "{" + str(u).upper() + "}"


def dir_key(rel):
    return hashlib.md5(rel.encode("utf-8")).hexdigest()[:12]


product_code = "{" + str(uuid.uuid4()).upper() + "}"
db = msilib.init_database(msi, schema, "MDiary", product_code, version4, "com.mdiary")
msilib.add_data(db, "Property", [
    ("UpgradeCode", UPGRADE_CODE),
    ("ARPNOMODIFY", "1"),
    ("ARPNOREPAIR", "1"),
])

# 中文界面：字符串池用 GBK(936) 代码页，产品语言 2052（zh-CN）。
# 代码页须在写入中文数据前设置；ASCII 标识符在 GBK 下不变。
si = db.GetSummaryInformation(20)
si.SetProperty(1, 936)          # PID_CODEPAGE
si.SetProperty(7, "x64;2052")   # PID_TEMPLATE
si.Persist()
_v = db.OpenView("UPDATE `Property` SET `Value`='2052' WHERE `Property`='ProductLanguage'")
_v.Execute(None)
_v.Close()

cab = msilib.CAB("data.cab")
root = msilib.Directory(db, cab, None, "SourceDir", "TARGETDIR", "SourceDir")
lad = msilib.Directory(db, cab, root, ".", "LocalAppDataFolder", ".")
install = msilib.Directory(db, cab, lad, pkg, "INSTALLFOLDER", "MDiary")
pm = msilib.Directory(db, cab, root, ".", "ProgramMenuFolder", ".")
appmenu = msilib.Directory(db, cab, pm, ".", "AppProgramMenu", "MDiary")

feature = msilib.Feature(
    db, "Main", "MDiary", "MDiary local-first Markdown diary", 1, 1,
    directory="INSTALLFOLDER",
)
feature.set_current()

# 目录树 + 每目录一个组件（GUID 由相对路径确定性生成，跨版本稳定）。
dir_objs = {"": install}


def dir_obj(rel):
    if rel in dir_objs:
        return dir_objs[rel]
    parent = dir_obj(os.path.dirname(rel))
    d = msilib.Directory(
        db, cab, parent, os.path.join(pkg, rel), "d" + dir_key(rel),
        os.path.basename(rel),
    )
    dir_objs[rel] = d
    return d


for base, dirs, files in os.walk(pkg):
    rel = os.path.relpath(base, pkg).replace("\\", "/")
    if rel == ".":
        rel = ""
    d = dir_obj(rel)
    if files:
        d.start_component(
            "c" + dir_key(rel), feature, 0, uuid=comp_uuid("dir:" + rel)
        )
        for f in sorted(files):
            d.add_file(f)
    dirs.sort()

# 空目录 llama\models：注册表键路径组件 + CreateFolder。
models = dir_objs.get("llama/models")
if models is not None:
    msilib.add_data(db, "Component", [
        ("ModelsDir", comp_uuid("ModelsDir"), models.logical, 4, None, "regModels"),
    ])
    msilib.add_data(db, "Registry", [
        ("regModels", 1, "Software\\MDiary", "models", "1", "ModelsDir"),
    ])
    msilib.add_data(db, "CreateFolder", [(models.logical, "ModelsDir")])
    msilib.add_data(db, "FeatureComponents", [("Main", "ModelsDir")])

# 开始菜单快捷方式（注册表键路径组件）。
msilib.add_data(db, "Component", [
    ("AppShortcut", comp_uuid("AppShortcut"), appmenu.logical, 4, None, "regInstalled"),
])
msilib.add_data(db, "Registry", [
    ("regInstalled", 1, "Software\\MDiary", "installed", "1", "AppShortcut"),
])
msilib.add_data(db, "Shortcut", [
    ("StartMenuExe", appmenu.logical, "MDiary", "AppShortcut",
     "[INSTALLFOLDER]mdiary.exe", None, "MDiary", None, None, None, 1,
     "INSTALLFOLDER"),
])
msilib.add_data(db, "FeatureComponents", [("Main", "AppShortcut")])

# 全版本检测（含降级）→ OLDPRODUCTS → RemoveExistingProducts。
msilib.add_data(db, "Upgrade", [
    (UPGRADE_CODE, "0.0.0", "99.99.99", None, 29, None, "OLDPRODUCTS"),
])
msilib.add_data(db, "InstallExecuteSequence", [
    ("FindRelatedProducts", None, 100),
    ("CostInitialize", None, 800),
    ("CostFinalize", None, 1000),
    ("InstallValidate", None, 1400),
    ("InstallInitialize", None, 1500),
    ("RemoveExistingProducts", None, 1550),
    ("ProcessComponents", None, 1700),
    ("UnpublishFeatures", None, 1800),
    ("RemoveRegistryValues", None, 1900),
    ("RemoveShortcuts", None, 2000),
    ("RemoveFiles", None, 2400),
    ("RemoveFolders", None, 2500),
    ("CreateFolders", None, 3700),
    ("InstallFiles", None, 4000),
    ("CreateShortcuts", None, 4500),
    ("RegisterProduct", None, 6100),
    ("PublishFeatures", None, 6300),
    ("PublishProduct", None, 6400),
    ("InstallFinalize", None, 6600),
])

# ── 最小中文安装 UI ─────────────────────────────────────────────
# 参照 Windows Installer SDK uisample 的序列与 WiX 对话框接线：
#   WelcomeDlg(新装)/MaintenanceDlg(已装) → EndDialog Return
#   → ProgressDlg(modeless, 在 ExecuteAction 前显示) → ExecuteAction
#   → 成功 FinishDlg(-1) / 取消 UserExitDlg(-2) / 失败 FatalErrorDlg(-3)
msilib.add_data(db, "Property", [("DefaultUIFont", "DlgFont8")])

msilib.add_data(db, "TextStyle", [
    ("DlgFont8", "Microsoft YaHei", 9, 0, 0),
    ("DlgFontTitle", "Microsoft YaHei", 12, 0, 1),
])

# Dialog: Dialog,HCentering,VCentering,Width,Height,Attributes,Title,First,Default,Cancel
# Attributes: 3=可见+模态；1=可见(无模式，用于进度条)
msilib.add_data(db, "Dialog", [
    ("WelcomeDlg",     50, 50, 370, 270, 3, "[ProductName] 安装", "Install", "Install", "Cancel"),
    ("MaintenanceDlg", 50, 50, 370, 270, 3, "[ProductName] 维护", "Repair",  "Repair",  "Cancel"),
    ("ProgressDlg",    50, 50, 370, 270, 1, "[ProductName] 安装", "Cancel",  "Cancel",  "Cancel"),
    ("FinishDlg",      50, 50, 370, 270, 3, "[ProductName] 安装", "Finish",  "Finish",  "Finish"),
    ("FatalErrorDlg",  50, 50, 370, 270, 3, "[ProductName] 安装", "Close",   "Close",   "Close"),
    ("UserExitDlg",    50, 50, 370, 270, 3, "[ProductName] 安装", "Close",   "Close",   "Close"),
    ("CancelDlg",      50, 50, 260, 100, 3, "[ProductName] 安装", "No",      "No",      "No"),
])

# Control: Dialog_,Control,Type,X,Y,W,H,Attributes,Property,Text,Next,Help
# 文本控件 65537=可见+透明；按钮/进度条 3=可见+可用；{\DlgFontTitle} 套用大标题字体
T = 65537
msilib.add_data(db, "Control", [
    # WelcomeDlg
    ("WelcomeDlg", "Title",  "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}欢迎安装 MDiary", None, None),
    ("WelcomeDlg", "Info1",  "Text", 15, 50, 340, 16, T, None, "MDiary —— 本地优先的 Markdown 日记软件。", None, None),
    ("WelcomeDlg", "Info2",  "Text", 15, 72, 340, 16, T, None, "安装位置：[INSTALLFOLDER]", None, None),
    ("WelcomeDlg", "Info3",  "Text", 15, 110, 340, 30, T, None, "点击“安装”开始安装；点击“取消”退出安装程序。", None, None),
    ("WelcomeDlg", "Install","PushButton", 220, 243, 66, 17, 3, None, "安装(&I)", None, None),
    ("WelcomeDlg", "Cancel", "PushButton", 295, 243, 66, 17, 3, None, "取消(&C)", None, None),
    # MaintenanceDlg
    ("MaintenanceDlg", "Title",  "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}MDiary 维护", None, None),
    ("MaintenanceDlg", "Info1",  "Text", 15, 50, 340, 16, T, None, "检测到已安装 MDiary [ProductVersion]。", None, None),
    ("MaintenanceDlg", "Info2",  "Text", 15, 72, 340, 16, T, None, "请选择要执行的操作：", None, None),
    ("MaintenanceDlg", "Repair", "PushButton", 120, 243, 66, 17, 3, None, "修复(&R)", None, None),
    ("MaintenanceDlg", "Remove", "PushButton", 200, 243, 66, 17, 3, None, "卸载(&U)", None, None),
    ("MaintenanceDlg", "Cancel", "PushButton", 295, 243, 66, 17, 3, None, "取消(&C)", None, None),
    # ProgressDlg（无模式）
    ("ProgressDlg", "Title",       "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}正在处理 MDiary", None, None),
    ("ProgressDlg", "StatusLabel", "Text", 15, 100, 50, 12, T, None, "进度：", None, None),
    ("ProgressDlg", "ActionText",  "Text", 65, 100, 290, 30, T, None, None, None, None),
    ("ProgressDlg", "ProgressBar", "ProgressBar", 15, 140, 340, 14, 3, None, None, None, None),
    ("ProgressDlg", "Cancel",      "PushButton", 295, 243, 66, 17, 3, None, "取消(&C)", None, None),
    # FinishDlg
    ("FinishDlg", "Title",  "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}完成", None, None),
    ("FinishDlg", "Info1",  "Text", 15, 50, 340, 16, T, None, "MDiary 安装程序已完成操作。", None, None),
    ("FinishDlg", "Info2",  "Text", 15, 72, 340, 16, T, None, "点击“完成”关闭安装程序。", None, None),
    ("FinishDlg", "Finish", "PushButton", 295, 243, 66, 17, 3, None, "完成(&F)", None, None),
    # FatalErrorDlg
    ("FatalErrorDlg", "Title", "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}安装失败", None, None),
    ("FatalErrorDlg", "Info1", "Text", 15, 50, 340, 16, T, None, "MDiary 安装过程中发生错误，未能完成安装。", None, None),
    ("FatalErrorDlg", "Info2", "Text", 15, 72, 340, 16, T, None, "请重新运行安装程序重试。", None, None),
    ("FatalErrorDlg", "Close", "PushButton", 295, 243, 66, 17, 3, None, "关闭(&C)", None, None),
    # UserExitDlg
    ("UserExitDlg", "Title", "Text", 15, 15, 340, 20, T, None, "{\\DlgFontTitle}已取消", None, None),
    ("UserExitDlg", "Info1", "Text", 15, 50, 340, 16, T, None, "MDiary 安装已被取消。", None, None),
    ("UserExitDlg", "Info2", "Text", 15, 72, 340, 16, T, None, "系统未做出任何更改。", None, None),
    ("UserExitDlg", "Close", "PushButton", 295, 243, 66, 17, 3, None, "关闭(&C)", None, None),
    # CancelDlg（确认取消）
    ("CancelDlg", "Info", "Text", 15, 15, 230, 30, T, None, "确定要取消 MDiary 安装吗？", None, None),
    ("CancelDlg", "Yes",  "PushButton", 60, 65, 66, 17, 3, None, "是(&Y)", None, None),
    ("CancelDlg", "No",   "PushButton", 140, 65, 66, 17, 3, None, "否(&N)", None, None),
])

# ControlEvent: Dialog_,Control_,Event,Argument,Condition,Ordering
# 形如 [REMOVE] 的 Event 表示“把该属性设为 Argument”。
msilib.add_data(db, "ControlEvent", [
    ("WelcomeDlg",     "Install", "EndDialog",   "Return",    "1", 1),
    ("WelcomeDlg",     "Cancel",  "SpawnDialog", "CancelDlg", "1", 1),
    ("MaintenanceDlg", "Repair",  "[REINSTALL]",     "ALL",  "1", 1),
    ("MaintenanceDlg", "Repair",  "[REINSTALLMODE]", "omus", "1", 2),
    ("MaintenanceDlg", "Repair",  "EndDialog",   "Return",    "1", 3),
    ("MaintenanceDlg", "Remove",  "[REMOVE]",    "ALL",       "1", 1),
    ("MaintenanceDlg", "Remove",  "EndDialog",   "Return",    "1", 2),
    ("MaintenanceDlg", "Cancel",  "SpawnDialog", "CancelDlg", "1", 1),
    ("ProgressDlg",    "Cancel",  "SpawnDialog", "CancelDlg", "1", 1),
    ("FinishDlg",      "Finish",  "EndDialog",   "Return",    "1", 1),
    ("FatalErrorDlg",  "Close",   "EndDialog",   "Exit",      "1", 1),
    ("UserExitDlg",    "Close",   "EndDialog",   "Exit",      "1", 1),
    ("CancelDlg",      "Yes",     "EndDialog",   "Exit",      "1", 1),
    ("CancelDlg",      "No",      "EndDialog",   "Return",    "1", 1),
])

# EventMapping: 让进度条/动作文本订阅安装器的进度消息
msilib.add_data(db, "EventMapping", [
    ("ProgressDlg", "ProgressBar", "SetProgress", "Progress"),
    ("ProgressDlg", "ActionText",  "ActionText",  "Text"),
    ("ProgressDlg", "ActionText",  "ActionData",  "Text"),
])

# ActionText: 安装动作的中文描述（进度区显示）
msilib.add_data(db, "ActionText", [
    ("CostInitialize",        "正在计算所需空间…", None),
    ("CostFinalize",          "正在计算所需空间…", None),
    ("InstallValidate",       "正在验证安装…", None),
    ("InstallInitialize",     "正在初始化安装…", None),
    ("RemoveExistingProducts","正在移除旧版本…", None),
    ("ProcessComponents",     "正在处理组件…", None),
    ("UnpublishFeatures",     "正在清理旧功能…", None),
    ("RemoveRegistryValues",  "正在清理注册表…", None),
    ("RemoveShortcuts",       "正在移除快捷方式…", None),
    ("RemoveFiles",           "正在移除文件…", None),
    ("RemoveFolders",         "正在移除目录…", None),
    ("CreateFolders",         "正在创建目录…", None),
    ("InstallFiles",          "正在复制文件…", None),
    ("CreateShortcuts",       "正在创建快捷方式…", None),
    ("RegisterProduct",       "正在注册产品…", None),
    ("PublishFeatures",       "正在发布功能…", None),
    ("PublishProduct",        "正在发布产品信息…", None),
    ("InstallFinalize",       "正在完成安装…", None),
])

# InstallUISequence: 负序号为终止对话框（-1 成功 / -2 取消 / -3 失败）
msilib.add_data(db, "InstallUISequence", [
    ("FindRelatedProducts", None, 200),
    ("CostInitialize",      None, 800),
    ("FileCost",            None, 900),
    ("CostFinalize",        None, 1000),
    ("WelcomeDlg",     "NOT Installed", 1230),
    ("MaintenanceDlg", "Installed AND NOT RESUME AND NOT Preselected", 1250),
    ("ProgressDlg",    None, 1280),
    ("ExecuteAction",  None, 1300),
    ("FinishDlg",      None, -1),
    ("UserExitDlg",    None, -2),
    ("FatalErrorDlg",  None, -3),
])

cab.commit(db)
db.Commit()
db.Close()
print("MSI OK", msi, os.path.getsize(msi), "ProductCode", product_code)