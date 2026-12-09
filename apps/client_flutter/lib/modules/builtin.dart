import 'ledger_module.dart';
import 'module_spec.dart';
import 'reading_module.dart';
import 'todo_module.dart';

/// 注册内置模块（幂等）。main 启动时调用；测试可自行注册替身。
void registerBuiltinModules() {
  if (ModuleRegistry.isModuleLang('mdiary-todo')) return;
  ModuleRegistry.register(TodoModule());
  ModuleRegistry.register(LedgerModule());
  ModuleRegistry.register(ReadingModule());
}
