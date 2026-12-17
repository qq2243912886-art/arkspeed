// ArkSpeed 核心 - 保存目录回落与同名后缀规划（设计文档 §2.2，FR-0204~0207）
// 目录优先级：用户所选授权目录 → 应用沙箱 Download 目录
import { context } from '@kit.AbilityKit';
import { FileUtil } from './FileUtil';

export class PathPlanner {
  // 解析保存目录：用户选择目录 → 沙箱 files/Download 回落
  static resolveSaveDir(userSelected: string, appContext: context.Context): string {
    if (userSelected.length > 0 && FileUtil.exists(userSelected)) {
      return userSelected;
    }
    const fallback = `${appContext.filesDir}/Download`;
    FileUtil.ensureDir(fallback);
    return fallback;
  }

  // 最终文件名规划：非法字符前置校验 + 同名 (n) 后缀（FR-0207）
  static async planFinalName(saveDir: string, fileName: string): Promise<string> {
    return FileUtil.dedupeName(fileName, saveDir, (p: string): Promise<boolean> => {
      return Promise.resolve(FileUtil.exists(p));
    });
  }
}