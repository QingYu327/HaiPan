import '../api/electricity_api.dart';
import '../models/models.dart';

/// 演示模式：调试页「演示模式」打开后，各数据源直接返回这套虚构内容，
/// 不读本地缓存、不访问教务网络，方便演示与截图而不暴露真实信息。
///
/// 只在调试开关打开时使用；关闭后各 Provider 会重新读取真实数据。
abstract final class DemoData {
  static const student = StudentInfo(
    xh: '2024012345',
    xm: '林小满',
    bjmc: '海洋科学 2402',
    zymc: '海洋科学',
    jgmc: '海洋与气象学院',
    njmc: '2024级',
    xb: '2',
    xnmc: '2026-2027',
  );

  static const _weeks = '1-16周';

  static Timetable timetable() {
    const all = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16};
    CourseEntry c(
      String name,
      String teacher,
      String room,
      int weekday,
      int start,
      int end,
    ) => CourseEntry(
      kcmc: name,
      teacher: teacher,
      room: room,
      weekday: weekday,
      startSection: start,
      endSection: end,
      zcd: _weeks,
      weeks: all,
    );
    final courses = [
      c('高等数学 A', '周敏', '海滨校区 2-301', 1, 3, 4),
      c('大学英语Ⅲ', '陈雅', '文科楼 B202', 1, 1, 2),
      c('体育Ⅲ', '郑凯', '东区田径场', 1, 7, 8),
      c('海洋学导论', '许海峰', '海科楼 305', 2, 1, 2),
      c('程序设计基础', '黄一帆', '实验楼 402', 2, 3, 4),
      c('马克思主义基本原理', '李静', '文科楼 A101', 2, 5, 6),
      c('数据结构', '黄一帆', '信息楼 208', 3, 1, 2),
      c('概率论与数理统计', '周敏', '海滨校区 2-305', 3, 3, 4),
      c('大学英语Ⅲ', '陈雅', '文科楼 B202', 4, 3, 4),
      c('海洋调查方法', '许海峰', '海科楼 401', 4, 5, 6),
      c('体育Ⅲ', '郑凯', '东区田径场', 4, 7, 8),
      c('数据结构实验', '黄一帆', '实验楼 403', 5, 1, 2),
      c('高等数学 A', '周敏', '海滨校区 2-301', 5, 3, 4),
      c('通识讲座', '林哲', '图书馆报告厅', 5, 7, 8),
      c('海洋文化与传播', '苏晚', '文科楼 C105', 6, 1, 2),
    ];
    return Timetable(
      courses: courses,
      sjk: const [
        CourseEntry(
          kcmc: '海洋科学专业见习',
          teacher: '许海峰',
          room: '湛江湾实验站',
          zcd: '12-13周',
          weeks: {12, 13},
        ),
      ],
      student: student,
      maxSection: 8,
    );
  }

  static List<Grade> grades() => [
    const Grade(
      kcmc: '高等数学 A',
      jxbId: 'demo_01',
      cj: '92',
      xf: '4.0',
      jd: '4.2',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '专业必修',
    ),
    const Grade(
      kcmc: '程序设计基础',
      jxbId: 'demo_02',
      cj: '95',
      xf: '3.0',
      jd: '4.5',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '专业必修',
    ),
    const Grade(
      kcmc: '海洋学导论',
      jxbId: 'demo_03',
      cj: '90',
      xf: '3.0',
      jd: '4.0',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '专业必修',
    ),
    const Grade(
      kcmc: '数据结构',
      jxbId: 'demo_04',
      cj: '91',
      xf: '3.0',
      jd: '4.0',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '专业必修',
    ),
    const Grade(
      kcmc: '大学英语Ⅲ',
      jxbId: 'demo_05',
      cj: '88',
      xf: '3.0',
      jd: '3.7',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '通识必修',
    ),
    const Grade(
      kcmc: '马克思主义基本原理',
      jxbId: 'demo_06',
      cj: '86',
      xf: '3.0',
      jd: '3.7',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '通识必修',
    ),
    const Grade(
      kcmc: '概率论与数理统计',
      jxbId: 'demo_07',
      cj: '84',
      xf: '3.0',
      jd: '3.5',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '专业必修',
    ),
    const Grade(
      kcmc: '体育Ⅲ',
      jxbId: 'demo_08',
      cj: '89',
      xf: '1.0',
      jd: '3.8',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xnm: '2026',
      xqm: '3',
      kcxzmc: '必修',
      kclbmc: '通识必修',
    ),
  ];

  /// 成绩分项明细：演示模式直接给本地数据，不访问教务网络
  static List<GradeComponent> gradeComponents(Grade grade) => [
    const GradeComponent(name: '平时成绩', ratio: '30%', score: '92'),
    const GradeComponent(name: '期中考试', ratio: '20%', score: '88'),
    GradeComponent(
      name: '期末考试',
      ratio: '50%',
      score: grade.cj.isEmpty ? '—' : grade.cj,
    ),
    GradeComponent(name: '总评成绩', score: grade.cj),
  ];

  static List<Exam> exams() => [
    const Exam(
      kcmc: '数据结构',
      kssj: '2026-12-18 09:00-11:00',
      cdmc: '信息楼 208',
      cdxqmc: '海滨校区',
      ksmc: '期末考试',
      ksfs: '闭卷',
    ),
    const Exam(
      kcmc: '高等数学 A',
      kssj: '2026-12-22 14:30-16:30',
      cdmc: '海滨校区 2-301',
      cdxqmc: '海滨校区',
      ksmc: '期末考试',
      ksfs: '闭卷',
    ),
    const Exam(
      kcmc: '大学英语Ⅲ',
      kssj: '2026-12-26 09:00-11:00',
      cdmc: '文科楼 B202',
      cdxqmc: '海滨校区',
      ksmc: '期末考试',
      ksfs: '闭卷',
    ),
  ];

  static ({List<AcademicCategory> categories, AcademicOverview overview})
  academic() {
    const done = CourseStatus.done;
    const inProgress = CourseStatus.inProgress;
    AcademicCourse course(
      String name,
      String cj,
      String jd,
      double xf,
      String group,
      CourseStatus status,
    ) => AcademicCourse(
      kcmc: name,
      cj: cj,
      jd: jd,
      xf: xf,
      kclbmc: group,
      kcXzmc: '必修',
      xnmc: '2026-2027',
      xqmmc: '第一学期',
      xdz: status == done ? '4' : '1',
      status: status,
    );
    final categories = [
      AcademicCategory(
        name: '专业必修',
        courses: [
          course('高等数学 A', '', '', 4, '专业必修', inProgress),
          course('程序设计基础', '', '', 3, '专业必修', inProgress),
          course('海洋学导论', '', '', 3, '专业必修', inProgress),
          course('数据结构', '', '', 3, '专业必修', inProgress),
          course('概率论与数理统计', '', '', 3, '专业必修', inProgress),
          course('线性代数', '88', '3.7', 3, '专业必修', done),
          course('大学物理 B', '85', '3.5', 3, '专业必修', done),
          course('海洋科学导论实验', '合格', '', 1, '专业必修', done),
        ],
      ),
      AcademicCategory(
        name: '通识必修',
        courses: [
          course('大学英语Ⅰ', '90', '4.0', 3, '通识必修', done),
          course('大学英语Ⅱ', '87', '3.7', 3, '通识必修', done),
          course('大学英语Ⅲ', '', '', 3, '通识必修', inProgress),
          course('马克思主义基本原理', '', '', 3, '通识必修', inProgress),
          course('体育Ⅰ', '91', '4.0', 1, '通识必修', done),
          course('体育Ⅱ', '90', '4.0', 1, '通识必修', done),
          course('体育Ⅲ', '', '', 1, '通识必修', inProgress),
        ],
      ),
      AcademicCategory(
        name: '通识选修',
        courses: [
          course('海洋文化与传播', '', '', 2, '通识选修', inProgress),
          course('艺术鉴赏', '优秀', '', 2, '通识选修', done),
        ],
      ),
    ];
    const overview = AcademicOverview(
      gpa: 3.86,
      planCourses: 46,
      passed: 31,
      failed: 0,
      notStarted: 8,
      inProgress: 7,
      categories: [
        AcademicCategoryStat(
          name: '专业必修',
          requireCredit: 68,
          earnedCredit: 24,
          totalCourse: 22,
          passedCourse: 12,
        ),
        AcademicCategoryStat(
          name: '通识必修',
          requireCredit: 32,
          earnedCredit: 17,
          totalCourse: 14,
          passedCourse: 9,
        ),
        AcademicCategoryStat(
          name: '通识选修',
          requireCredit: 10,
          earnedCredit: 4,
          totalCourse: 4,
          passedCourse: 2,
        ),
      ],
    );
    return (categories: categories, overview: overview);
  }

  static ElectricityView electricity() => ElectricityView(
    name: '林小满',
    phone: '13800001234',
    roomName: '海滨校区 6-412',
    roomId: 'demo-room',
    comAddress: '海滨校区 6 栋 412',
    leftMoney: '48.60',
    remaining: '正常用电',
    price: '0.65',
    meterData: '1234.5',
    preUseDay: '3.2',
    meterStatus: '合闸',
    onlineStatus: '在线',
    updatedAt: '今天 08:30',
  );

  static RankPageMeta rankMeta() => const RankPageMeta(
    xnqOptions: [
      RankOption(value: '202612', label: '2026-2027-1'),
      RankOption(value: '202606', label: '2025-2026-2'),
    ],
    cjxzmOptions: [
      RankOption(value: 'zdz', label: '总评成绩'),
      RankOption(value: 'zgcj', label: '最高成绩'),
    ],
    tjfwOptions: [
      RankOption(value: 'njzy', label: '年级专业'),
      RankOption(value: 'bj', label: '班级'),
    ],
    defCjxzm: 'zdz',
    defTjfw: 'njzy',
  );

  static RankResult rank() => const RankResult(
    totalCount: 4,
    items: [
      RankItem(
        xh: '2024012301',
        xm: '陈一',
        pjxfjd: '4.12',
        pm: '1',
        zymc: '海洋科学',
        bj: '海洋科学 2402',
      ),
      RankItem(
        xh: '2024012345',
        xm: '林小满',
        pjxfjd: '3.86',
        pm: '2',
        zymc: '海洋科学',
        bj: '海洋科学 2402',
      ),
      RankItem(
        xh: '2024012377',
        xm: '苏晚',
        pjxfjd: '3.72',
        pm: '3',
        zymc: '海洋科学',
        bj: '海洋科学 2402',
      ),
      RankItem(
        xh: '2024012390',
        xm: '周予安',
        pjxfjd: '3.65',
        pm: '4',
        zymc: '海洋科学',
        bj: '海洋科学 2402',
      ),
    ],
  );
}
