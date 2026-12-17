// ArkSpeed UI 层字符串常量（资源系统占位：UI 文案集中于 UiStrings，便于评审与替换）
// 与 resources/base/element/string.json 文案保持一致
export const UI_STRINGS: Record<string, string> = {
  'app_name': 'ArkSpeed',
  'tab_tasks': '任务',
  'tab_settings': '设置',
  'new_task': '新建任务',
  'status_pending': '等待中',
  'status_running': '下载中',
  'status_paused': '已暂停',
  'status_completed': '已完成',
  'status_failed': '失败',
  'status_verifying': '校验中',
  'err_bad_link': '无法识别的链接，请检查格式',
  'err_bad_ed2k': 'ed2k 链接格式错误',
  'err_parse_timeout': '解析超时',
  'err_need_parse_first': '请先解析有效链接',
  'msg_experimental': '实验性',
  'msg_delete_task_only': '仅删除任务',
  'msg_delete_with_file': '删除任务并删除文件',
  'msg_unknown_size': '未知大小',
  'msg_no_active_conn': '暂无活跃连接',
};

export function resourceManager(): Record<string, string> {
  return UI_STRINGS;
}