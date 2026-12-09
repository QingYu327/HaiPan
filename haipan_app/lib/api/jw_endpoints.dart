/// 正方教务 V9 接口端点与菜单码（`gnmkdm`）集中定义。
///
/// 背景：教务接口层原先在每个 Api 类里散落 `'/kbcx/...'`、`'N2151'` 等字面量。
/// 这些值属于「正方产品约定 + 学校部署」的混合体：多数路径与菜单码是产品标准，
/// 少数会随学校/版本调整。集中到本文件后，适配其它学校或版本时只需改这里，
/// 业务代码不再出现魔法字符串。
///
/// 注意：
/// - 路径大小写必须原样保留（如 `cxXkmdcx` / `cxXkxfhtkqk` 是小写 k）。
/// - 详情/弹窗类接口是否必须带 `gnmkdm` 因部署而异，见各 Api 内的注释。
class JwGnmkdm {
  JwGnmkdm._();

  static const personalInfo = 'N100801';
  static const timetable = 'N2151';
  static const weekTimetable = 'N2154';
  static const emptyRoom = 'N2155';
  static const selectionList = 'N255010';
  static const selectionCredit = 'N255076';
  static const grade = 'N305005';
  static const exam = 'N358105';
  static const academic = 'N105515';
  static const rank = 'N309106';
}

class JwPaths {
  JwPaths._();

  // 个人信息
  static const personalInfo = '/xsxxxggl/xsgrxxwh_cxXsgrxx.html';

  // 课表 / 校历
  static const timetable = '/kbcx/xskbcx_cxXsgrkb.html';
  static const timetablePage = '/kbcx/xskbcx_cxXsgrkbIndex.html';
  static const calendar = '/kbcx/xskbcxZccx_cxZcByXnxq.html';

  // 成绩
  static const grade = '/cjcx/cjcx_cxDgXscj.html';
  static const gradeDetail = '/cjcx/cjcx_cxCjxqGjh.html';

  // 考试
  static const exam = '/kwgl/kscx_cxXsksxxIndex.html';

  // 学业情况
  static const academicPage = '/xsxy/xsxyqk_cxXsxyqkIndex.html';
  static const academicCourses = '/xsxy/xsxyqk_cxJxzxjhxfyqKcxx.html';
  /// 方案外/其他课程明细（`FKcxx` 变体）
  static const academicCoursesAlt = '/xsxy/xsxyqk_cxJxzxjhxfyqFKcxx.html';

  // 选课
  static const selectionList = '/xkcx/xkmdcx_cxXkmdcxIndex.html';
  static const selectionCredit = '/xkcx/xkmdcx_cxXkxfhtkqkIndex.html';
  static const courseInfo = '/xkgl/common_cxKcxxModel.html';

  // 绩点排名
  static const rank = '/cjpmtj/cjpmtj_cxPjxfjdpmcxIndex.html';

  // 空教室
  static const emptyRoom = '/cdjy/cdjy_cxKxcdlb.html';
}

/// 学业修读计划里由接口约定的「伪节点」。
class JwPlanNodes {
  JwPlanNodes._();

  /// 方案外 / 其他课程修读要求。页面节点 id 为动态 GUID，
  /// 该固定值用于兜底查询计划外的自主选修课程。
  static const otherCourses = 'qtkcxfyq';
}

/// 生成页面入口 Referer（`?gnmkdm=...&layout=default`）。
String jwPageReferer(String path, String gnmkdm) =>
    '$path?gnmkdm=$gnmkdm&layout=default';
