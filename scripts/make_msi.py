"""MDiary MSI 建库（Python msilib，由 make-msi.ps1 调用）。

不用 WiX light：其 TempFileCollection 在高完整性进程里建带 ACE 的临时目录
需要被禁用的特权。msilib 走 FCI 直接打包 + COM 建表，无此问题。

安装语义：per-user 到 %LOCALAPPDATA%\\MDiary，开始菜单快捷方式，
全版本检测覆盖安装（含降级）；卸载不删用户数据目录。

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

cab.commit(db)
db.Commit()
db.Close()
print("MSI OK", msi, os.path.getsize(msi), "ProductCode", product_code)