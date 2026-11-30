import 'dart:convert';
import 'dart:io';

import 'package:english_village/data/models/course.dart';
import 'package:english_village/data/models/learning_language.dart';
import 'package:english_village/data/models/skill_practice.dart';

import 'generate_skill_practice.dart' show exerciseToJson;

/// 与 exerciseToJson 相同，但额外输出 language（影响 NFC 判分归一化）。
Map<String, dynamic> _exerciseJson(Exercise e) => {
  ...exerciseToJson(e),
  'language': e.language.name,
};

/// 中文/梵文专项练习题库生成器。
///
/// 内容原则（设计文档 12.2/12.3/12.4）：
/// - 无音频安全题型：只产出 translateChoice（识读/意义选择）；
/// - 中文声调练习：选项为同一音节的四个声调变体（最小对立对）；
/// - 中文汉字识读：双向（字→义、义→字），干扰项取同批已学词；
/// - 梵文天城体辨认：只考课程已教字母与音节；
/// - 梵文长短元音：选项只在元音长短上不同，字母均来自已教集合；
/// - 瑜伽梵文：课堂常用术语，识读（天城体 → IAST）与意义（IAST → 中文）各一题，
///   每题通过 audioId 关联内置参考发音。

// ---------------------------------------------------------------------------
// 中文声调练习
// ---------------------------------------------------------------------------

const _toneForms = <String, List<String>>{
  'a': ['a', 'ā', 'á', 'ǎ', 'à'],
  'e': ['e', 'ē', 'é', 'ě', 'è'],
  'i': ['i', 'ī', 'í', 'ǐ', 'ì'],
  'o': ['o', 'ō', 'ó', 'ǒ', 'ò'],
  'u': ['u', 'ū', 'ú', 'ǔ', 'ù'],
  'ü': ['ü', 'ǖ', 'ǘ', 'ǚ', 'ǜ'],
};

/// 找出读音中的标调元音，返回四个声调变体（一声到四声）。
List<String> toneVariants(String reading) {
  for (var i = 0; i < reading.length; i++) {
    for (final entry in _toneForms.entries) {
      final forms = entry.value;
      if (forms.contains(reading[i]) && reading[i] != entry.key) {
        return [
          for (var t = 1; t <= 4; t++) reading.replaceRange(i, i + 1, forms[t]),
        ];
      }
    }
  }
  throw ArgumentError('未找到标调元音: $reading');
}

/// （汉字, 读音, 词义）——均来自中文课程已学语料。
const _toneItems = <(String, String, String)>[
  ('妈', 'mā', 'mother'),
  ('麻', 'má', 'hemp'),
  ('马', 'mǎ', 'horse'),
  ('骂', 'mà', 'to scold'),
  ('你', 'nǐ', 'you'),
  ('好', 'hǎo', 'good'),
  ('我', 'wǒ', 'I; me'),
  ('他', 'tā', 'he'),
  ('是', 'shì', 'to be'),
  ('叫', 'jiào', 'to be called'),
  ('老', 'lǎo', 'old'),
  ('学', 'xué', 'to study'),
  ('一', 'yī', 'one'),
  ('二', 'èr', 'two'),
  ('三', 'sān', 'three'),
  ('四', 'sì', 'four'),
  ('五', 'wǔ', 'five'),
  ('个', 'gè', '(measure word)'),
  ('人', 'rén', 'person'),
  ('书', 'shū', 'book'),
  ('茶', 'chá', 'tea'),
  ('喝', 'hē', 'to drink'),
  ('想', 'xiǎng', 'to want; to think'),
  ('要', 'yào', 'to want; to order'),
  ('米', 'mǐ', 'rice'),
  ('饭', 'fàn', 'meal; cooked rice'),
  ('吃', 'chī', 'to eat'),
];

List<Exercise> _buildChineseTones() {
  return [
    for (var i = 0; i < _toneItems.length; i++)
      () {
        final (hanzi, reading, gloss) = _toneItems[i];
        final variants = toneVariants(reading);
        // 轮换答案位置，避免答案总在同一处
        final shift = i % 4;
        final options = [
          ...variants.sublist(shift),
          ...variants.sublist(0, shift),
        ];
        return Exercise(
          id: 'zht${(i + 1).toString().padLeft(2, '0')}',
          type: ExerciseType.translateChoice,
          prompt: 'Choose the correct pinyin for $hanzi ($gloss)',
          sentence: reading,
          options: options,
          answer: reading,
          language: LearningLanguage.chinese,
        );
      }(),
  ];
}

// ---------------------------------------------------------------------------
// 中文汉字识读
// ---------------------------------------------------------------------------

/// （汉字词, 拼音, 词义）——均来自中文课程已学语料，词义互不相同。
const _charWords = <(String, String, String)>[
  ('妈', 'mā', 'mother'),
  ('好', 'hǎo', 'good'),
  ('谢谢', 'xièxie', 'thanks'),
  ('再见', 'zàijiàn', 'goodbye'),
  ('我', 'wǒ', 'I; me'),
  ('叫', 'jiào', 'to be called'),
  ('老师', 'lǎoshī', 'teacher'),
  ('学生', 'xuésheng', 'student'),
  ('是', 'shì', 'to be'),
  ('他', 'tā', 'he'),
  ('一', 'yī', 'one'),
  ('二', 'èr', 'two'),
  ('三', 'sān', 'three'),
  ('四', 'sì', 'four'),
  ('五', 'wǔ', 'five'),
  ('人', 'rén', 'person'),
  ('书', 'shū', 'book'),
  ('茶', 'chá', 'tea'),
  ('咖啡', 'kāfēi', 'coffee'),
  ('喝', 'hē', 'to drink'),
  ('想', 'xiǎng', 'to want; to think'),
  ('要', 'yào', 'to want; to order'),
  ('米饭', 'mǐfàn', 'cooked rice'),
  ('面条', 'miàntiáo', 'noodles'),
  ('吃', 'chī', 'to eat'),
];

List<Exercise> _buildChineseCharacters() {
  final exercises = <Exercise>[];
  final n = _charWords.length;
  for (var i = 0; i < n; i++) {
    final (hanzi, pinyin, gloss) = _charWords[i];
    // 字 → 义
    final glossOptions = [
      gloss,
      _charWords[(i + 1) % n].$3,
      _charWords[(i + 2) % n].$3,
      _charWords[(i + 3) % n].$3,
    ];
    final gShift = i % 4;
    exercises.add(
      Exercise(
        id: 'zhc${(exercises.length + 1).toString().padLeft(2, '0')}',
        type: ExerciseType.translateChoice,
        prompt: 'What does $hanzi mean?',
        sentence: gloss,
        options: [
          ...glossOptions.sublist(gShift),
          ...glossOptions.sublist(0, gShift),
        ],
        answer: gloss,
        language: LearningLanguage.chinese,
      ),
    );
    // 义 → 字
    final hanziOptions = [
      hanzi,
      _charWords[(i + 1) % n].$1,
      _charWords[(i + 2) % n].$1,
      _charWords[(i + 3) % n].$1,
    ];
    final hShift = (i + 1) % 4;
    exercises.add(
      Exercise(
        id: 'zhc${(exercises.length + 1).toString().padLeft(2, '0')}',
        type: ExerciseType.translateChoice,
        prompt: 'Select the characters: $gloss',
        sentence: hanzi,
        options: [
          ...hanziOptions.sublist(hShift),
          ...hanziOptions.sublist(0, hShift),
        ],
        answer: hanzi,
        language: LearningLanguage.chinese,
      ),
    );
  }
  return exercises;
}

// ---------------------------------------------------------------------------
// 梵文天城体辨认（只考课程已教字母与音节）
// ---------------------------------------------------------------------------

const _saVowelSigns = <(String, String)>[
  ('अ', 'a'),
  ('आ', 'ā'),
  ('इ', 'i'),
  ('ई', 'ī'),
  ('उ', 'u'),
  ('ऊ', 'ū'),
  ('ए', 'e'),
  ('ऐ', 'ai'),
  ('ओ', 'o'),
  ('औ', 'au'),
];

const _saConsonants = <(String, String)>[
  ('क', 'ka'),
  ('म', 'ma'),
  ('न', 'na'),
  ('त', 'ta'),
  ('ट', 'ṭa'),
  ('प', 'pa'),
  ('ब', 'ba'),
  ('र', 'ra'),
  ('ल', 'la'),
  ('स', 'sa'),
];

const _saSyllables = <(String, String)>[
  ('का', 'kā'),
  ('कि', 'ki'),
  ('की', 'kī'),
  ('मा', 'mā'),
  ('मि', 'mi'),
  ('मी', 'mī'),
  ('ना', 'nā'),
  ('नि', 'ni'),
  ('नी', 'nī'),
  ('ता', 'tā'),
  ('ति', 'ti'),
  ('ती', 'tī'),
  ('टा', 'ṭā'),
  ('टि', 'ṭi'),
  ('टी', 'ṭī'),
  ('पा', 'pā'),
  ('पि', 'pi'),
  ('पी', 'pī'),
  ('बा', 'bā'),
  ('बि', 'bi'),
  ('बी', 'bī'),
  ('रा', 'rā'),
  ('रि', 'ri'),
  ('री', 'rī'),
  ('ला', 'lā'),
  ('लि', 'li'),
  ('ली', 'lī'),
  ('सा', 'sā'),
  ('सि', 'si'),
  ('सी', 'sī'),
];

List<Exercise> _saLetterExercises(
  String idPrefix,
  int startIndex,
  List<(String, String)> items,
) {
  final n = items.length;
  return [
    for (var i = 0; i < n; i++)
      () {
        final (sign, iast) = items[i];
        final distractors = [
          items[(i + 1) % n].$2,
          items[(i + 2) % n].$2,
          items[(i + 3) % n].$2,
        ];
        final insertAt = i % 4;
        final options = [...distractors]..insert(insertAt, iast);
        return Exercise(
          id: '$idPrefix${(startIndex + i).toString().padLeft(2, '0')}',
          type: ExerciseType.translateChoice,
          prompt: '选择 IAST：$sign',
          sentence: iast,
          options: options,
          answer: iast,
          language: LearningLanguage.sanskrit,
        );
      }(),
  ];
}

List<Exercise> _buildSanskritLetters() {
  return [
    ..._saLetterExercises('sal', 1, _saVowelSigns),
    ..._saLetterExercises('sal', _saVowelSigns.length + 1, _saConsonants),
    ..._saLetterExercises(
      'sal',
      _saVowelSigns.length + _saConsonants.length + 1,
      _saSyllables,
    ),
  ];
}

// ---------------------------------------------------------------------------
// 梵文长短元音辨析（选项只在元音长短上不同）
// ---------------------------------------------------------------------------

/// 课程已学词与由已教字母组成的字符串（天城体, IAST）。
const _saLengthItems = <(String, String)>[
  ('मम', 'mama'),
  ('नाम', 'nāma'),
  ('आम', 'āma'),
  ('काक', 'kāka'),
  ('नट', 'naṭa'),
  ('मट', 'maṭa'),
  ('मत', 'mata'),
  ('नत', 'nata'),
  ('तत', 'tata'),
  ('टट', 'ṭaṭa'),
  ('मित', 'mita'),
  ('कित', 'kita'),
  ('नीत', 'nīta'),
  ('तीन', 'tīna'),
  ('मीन', 'mīna'),
  ('कीन', 'kīna'),
  ('काल', 'kāla'),
  ('बल', 'bala'),
  ('गत', 'gata'),
  ('नील', 'nīla'),
  ('पान', 'pāna'),
  ('बाल', 'bāla'),
  ('रात', 'rāta'),
  ('लाल', 'lāla'),
  ('साल', 'sāla'),
  ('पित', 'pita'),
  ('बित', 'bita'),
  ('रित', 'rita'),
  ('लित', 'lita'),
  ('सित', 'sita'),
  ('पिन', 'pina'),
  ('बिन', 'bina'),
];

const _saFlip = {'a': 'ā', 'ā': 'a', 'i': 'ī', 'ī': 'i', 'u': 'ū', 'ū': 'u'};

/// 找出 IAST 中的元音位置，生成 4 个长短组合（原式 + 三种翻转）。
List<String> lengthVariants(String iast) {
  final positions = <int>[];
  for (var i = 0; i < iast.length; i++) {
    if (_saFlip.containsKey(iast[i])) positions.add(i);
  }
  if (positions.length != 2) {
    throw ArgumentError('需要恰好两个元音: $iast');
  }
  String flipAt(String s, int pos) =>
      s.replaceRange(pos, pos + 1, _saFlip[s[pos]]!);
  final variants = {
    iast,
    flipAt(iast, positions[0]),
    flipAt(iast, positions[1]),
    flipAt(flipAt(iast, positions[0]), positions[1]),
  }.toList();
  if (variants.length != 4) {
    throw ArgumentError('长短变体不唯一: $iast');
  }
  return variants;
}

List<Exercise> _buildSanskritVowels() {
  return [
    for (var i = 0; i < _saLengthItems.length; i++)
      () {
        final (sign, iast) = _saLengthItems[i];
        final variants = lengthVariants(iast);
        final others = variants.where((v) => v != iast).toList();
        final insertAt = i % 4;
        final options = [...others]..insert(insertAt, iast);
        return Exercise(
          id: 'sav${(i + 1).toString().padLeft(2, '0')}',
          type: ExerciseType.translateChoice,
          prompt: '选择正确的 IAST：$sign',
          sentence: iast,
          options: options,
          answer: iast,
          language: LearningLanguage.sanskrit,
        );
      }(),
  ];
}

// ---------------------------------------------------------------------------
// 瑜伽梵文（课堂常用术语：识读 + 意义）
// ---------------------------------------------------------------------------

/// （天城体, IAST, 中文释义, 音频 id）——均为瑜伽课堂常见术语。
typedef _YogaTerm = (String, String, String, String);

const _saYogaTerms = <_YogaTerm>[
  ('नमस्ते', 'namaste', '合十礼', 'namaste'),
  ('ॐ', 'oṃ', '唵（神圣音节）', 'om'),
  ('योग', 'yoga', '瑜伽', 'yoga'),
  ('आसन', 'āsana', '体式', 'asana'),
  ('प्राणायाम', 'prāṇāyāma', '调息', 'pranayama'),
  ('श्वास', 'śvāsa', '呼吸', 'shvasa'),
  ('शान्तिः', 'śāntiḥ', '和平', 'shanti'),
  ('गुरु', 'guru', '上师', 'guru'),
  ('मन्त्र', 'mantra', '曼陀罗', 'mantra'),
  ('ध्यान', 'dhyāna', '冥想', 'dhyana'),
  ('मुद्रा', 'mudrā', '手印', 'mudra'),
  ('बन्ध', 'bandha', '收束法', 'bandha'),
  ('चक्र', 'chakra', '脉轮', 'chakra'),
  ('सूर्य नमस्कार', 'sūrya namaskāra', '拜日式', 'suryanamaskara'),
  ('ताडासन', 'tāḍāsana', '山式', 'tadasana'),
  ('वृक्षासन', 'vṛkṣāsana', '树式', 'vrikshasana'),
  ('वीरभद्रासन', 'vīrabhadrāsana', '战士式', 'virabhadrasana'),
  ('शवासन', 'śavāsana', '挺尸式', 'shavasana'),
  ('बालासन', 'bālāsana', '婴儿式', 'balasana'),
  ('भुजङ्गासन', 'bhujaṅgāsana', '眼镜蛇式', 'bhujangasana'),
  ('पद्मासन', 'padmāsana', '莲花式', 'padmasana'),
  ('त्रिकोणासन', 'trikoṇāsana', '三角式', 'trikonasana'),
  ('उष्ट्रासन', 'uṣṭrāsana', '骆驼式', 'ustrasana'),
  ('मत्स्यासन', 'matsyāsana', '鱼式', 'matsyasana'),
  ('सुखासन', 'sukhāsana', '简易坐', 'sukhasana'),
  ('वज्रासन', 'vajrāsana', '金刚坐', 'vajrasana'),
  ('उत्तानासन', 'uttānāsana', '站立前屈', 'uttanasana'),
  ('सेतु बन्ध', 'setu bandha', '桥式', 'setubandha'),
  ('हलासन', 'halāsana', '犁式', 'halasana'),
  ('वीरासन', 'vīrāsana', '英雄坐', 'virasana'),
  ('प्राण', 'prāṇa', '生命力', 'prana'),
  ('अहिंसा', 'ahiṃsā', '不害', 'ahimsa'),
  ('सत्य', 'satya', '真实', 'satya'),
  ('तपस्', 'tapas', '苦行', 'tapas'),
  ('आनन्द', 'ānanda', '喜乐', 'ananda'),
  ('कर्म', 'karma', '业', 'karma'),
  ('भक्ति', 'bhakti', '虔信', 'bhakti'),
  ('जप', 'japa', '持诵', 'japa'),
  ('हृदय', 'hṛdaya', '心', 'hrdaya'),
  ('नमस्कार', 'namaskāra', '礼敬', 'namaskara'),
];

/// 多词体式按《瑜伽之光》分写。修饰词单独成词；已连音的部分仍连写
/// （如 śvānāsana、candrāsana、pārśvakoṇāsana）。音频 id 保持连写。
const _saYogaMoreAsanas = <_YogaTerm>[
  ('अधो मुख श्वानासन', 'adho mukha śvānāsana', '下犬式', 'adhomukhashvanasana'),
  (
    'ऊर्ध्व मुख श्वानासन',
    'ūrdhva mukha śvānāsana',
    '上犬式',
    'urdhvamukhashvanasana',
  ),
  ('उत्कटासन', 'utkaṭāsana', '幻椅式', 'utkatasana'),
  ('दण्डासन', 'daṇḍāsana', '手杖式', 'dandasana'),
  ('नावासन', 'nāvāsana', '船式', 'navasana'),
  ('गरुडासन', 'garuḍāsana', '鹰式', 'garudasana'),
  ('अर्ध चन्द्रासन', 'ardha candrāsana', '半月式', 'ardhachandrasana'),
  (
    'उत्थित पार्श्वकोणासन',
    'utthita pārśvakoṇāsana',
    '伸展侧角式',
    'utthitaparshvakonasana',
  ),
];

const _saYogaBreath = <_YogaTerm>[
  ('पूरक', 'pūraka', '吸气', 'puraka'),
  ('रेचक', 'recaka', '呼气', 'recaka'),
  ('कुम्भक', 'kumbhaka', '屏息', 'kumbhaka'),
  ('उज्जायी', 'ujjāyī', '胜利式呼吸', 'ujjayi'),
  ('भस्त्रिका', 'bhastrikā', '风箱式呼吸', 'bhastrika'),
  ('भ्रामरी', 'bhrāmarī', '蜂鸣式呼吸', 'bhramari'),
  ('शीतली', 'śītalī', '清凉式呼吸', 'shitali'),
  ('नाडीशोधन', 'nāḍīśodhana', '经脉净化调息', 'nadishodhana'),
];

const _saYogaClassroom = <_YogaTerm>[
  ('ऊर्ध्व', 'ūrdhva', '向上', 'urdhva'),
  ('अधः', 'adhaḥ', '向下', 'adhah'),
  ('वाम', 'vāma', '左侧', 'vama'),
  ('दक्षिण', 'dakṣiṇa', '右侧', 'dakshina'),
  ('हस्त', 'hasta', '手', 'hasta'),
  ('पाद', 'pāda', '脚', 'pada'),
  ('जानु', 'jānu', '膝', 'janu'),
  ('मुख', 'mukha', '面部', 'mukha'),
];

List<Exercise> _buildSanskritYoga(List<_YogaTerm> terms, {int idOffset = 0}) {
  final exercises = <Exercise>[];
  final n = terms.length;
  for (var i = 0; i < n; i++) {
    final (sign, iast, gloss, audioId) = terms[i];
    String nextId() =>
        'syg${(idOffset + exercises.length + 1).toString().padLeft(2, '0')}';

    // 识读：天城体 → IAST（prompt 带中文释义，供反馈栏展示）
    final iastOptions = [
      iast,
      terms[(i + 1) % n].$2,
      terms[(i + 2) % n].$2,
      terms[(i + 3) % n].$2,
    ];
    final iastShift = i % 4;
    exercises.add(
      Exercise(
        id: nextId(),
        type: ExerciseType.translateChoice,
        prompt: '选择 IAST：$gloss',
        sentence: iast,
        options: [
          ...iastOptions.sublist(iastShift),
          ...iastOptions.sublist(0, iastShift),
        ],
        answer: iast,
        language: LearningLanguage.sanskrit,
        support: sign,
        audioId: audioId,
      ),
    );

    // 意义：IAST → 中文（support 带天城体，供反馈栏展示）
    final glossOptions = [
      gloss,
      terms[(i + 1) % n].$3,
      terms[(i + 2) % n].$3,
      terms[(i + 3) % n].$3,
    ];
    final glossShift = (i + 1) % 4;
    exercises.add(
      Exercise(
        id: nextId(),
        type: ExerciseType.translateChoice,
        prompt: '“$iast” 是什么意思？',
        sentence: gloss,
        options: [
          ...glossOptions.sublist(glossShift),
          ...glossOptions.sublist(0, glossShift),
        ],
        answer: gloss,
        language: LearningLanguage.sanskrit,
        support: sign,
        audioId: audioId,
      ),
    );
  }
  return exercises;
}

// ---------------------------------------------------------------------------
// 瑜伽英文（课堂术语与指令：听音识义 + 译英）
// ---------------------------------------------------------------------------

/// （英文名, 中文释义）——与 _saYogaTerms 顺序一一对应。
const _enYogaTerms = <(String, String)>[
  ('namaste', '合十礼'),
  ('om', '唵（神圣音节）'),
  ('yoga', '瑜伽'),
  ('pose', '体式'),
  ('breath control', '调息'),
  ('breath', '呼吸'),
  ('peace', '和平'),
  ('teacher', '上师'),
  ('mantra', '曼陀罗'),
  ('meditation', '冥想'),
  ('hand gesture', '手印'),
  ('energy lock', '收束法'),
  ('energy center', '脉轮'),
  ('sun salutation', '拜日式'),
  ('mountain pose', '山式'),
  ('tree pose', '树式'),
  ('warrior pose', '战士式'),
  ('corpse pose', '挺尸式'),
  ("child's pose", '婴儿式'),
  ('cobra pose', '眼镜蛇式'),
  ('lotus pose', '莲花式'),
  ('triangle pose', '三角式'),
  ('camel pose', '骆驼式'),
  ('fish pose', '鱼式'),
  ('easy pose', '简易坐'),
  ('thunderbolt pose', '金刚坐'),
  ('forward fold', '站立前屈'),
  ('bridge pose', '桥式'),
  ('plough pose', '犁式'),
  ('hero pose', '英雄坐'),
  ('life force', '生命力'),
  ('non-harming', '不害'),
  ('truth', '真实'),
  ('austerity', '苦行'),
  ('bliss', '喜乐'),
  ('karma', '业'),
  ('devotion', '虔信'),
  ('chanting', '持诵'),
  ('heart', '心'),
  ('salutation', '礼敬'),
];

/// （英文指令句, 中文释义）——瑜伽课堂高频口令。
const _enYogaCues = <(String, String)>[
  ('Breathe in.', '吸气'),
  ('Breathe out.', '呼气'),
  ('Hold the pose.', '保持体式'),
  ('Relax your shoulders.', '放松肩膀'),
  ('Straighten your spine.', '挺直脊柱'),
  ('Look at your hands.', '看你的手'),
  ('Close your eyes.', '闭上眼睛'),
  ('Sit cross-legged.', '盘腿坐'),
  ('Place your hands on your knees.', '把手放在膝盖上'),
  ('Lift your arms.', '抬起手臂'),
  ('Bend your knees.', '弯曲膝盖'),
  ('Stretch your legs.', '伸展双腿'),
  ('Turn to the left.', '向左转'),
  ('Come back to center.', '回到中间'),
  ('Rest for a moment.', '休息片刻'),
  ("Let's begin.", '我们开始吧'),
];

/// 同一批条目出两题：英文题干选中文释义、中文题干选英文表达。
List<Exercise> _englishYogaExercises(
  List<(String, String)> entries,
  List<Exercise> sink,
) {
  final n = entries.length;
  final out = <Exercise>[];
  for (var i = 0; i < n; i++) {
    final (english, gloss) = entries[i];
    String nextId() => 'eyg${(sink.length + out.length + 1).toString().padLeft(2, '0')}';

    // 听音识义：英文 → 中文
    final glossOptions = [
      gloss,
      entries[(i + 1) % n].$2,
      entries[(i + 2) % n].$2,
      entries[(i + 3) % n].$2,
    ];
    final glossShift = i % 4;
    out.add(
      Exercise(
        id: nextId(),
        type: ExerciseType.translateChoice,
        prompt: english,
        sentence: english,
        options: [
          ...glossOptions.sublist(glossShift),
          ...glossOptions.sublist(0, glossShift),
        ],
        answer: gloss,
        language: LearningLanguage.english,
      ),
    );

    // 译英：中文 → 英文
    final englishOptions = [
      english,
      entries[(i + 1) % n].$1,
      entries[(i + 2) % n].$1,
      entries[(i + 3) % n].$1,
    ];
    final englishShift = (i + 1) % 4;
    out.add(
      Exercise(
        id: nextId(),
        type: ExerciseType.translateChoice,
        prompt: '“$gloss” 用英语怎么说？',
        sentence: english,
        options: [
          ...englishOptions.sublist(englishShift),
          ...englishOptions.sublist(0, englishShift),
        ],
        answer: english,
        language: LearningLanguage.english,
      ),
    );
  }
  return out;
}

List<Exercise> _buildEnglishYoga() {
  final exercises = <Exercise>[];
  exercises.addAll(_englishYogaExercises(_enYogaTerms, exercises));
  exercises.addAll(_englishYogaExercises(_enYogaCues, exercises));
  return exercises;
}

// ---------------------------------------------------------------------------
// 输出
// ---------------------------------------------------------------------------

Map<String, dynamic> _chapterPayload(
  String id,
  String title,
  String subtitle,
  List<Exercise> exercises,
) =>
    {
      'id': id,
      'title': title,
      'subtitle': subtitle,
      'exercises': [for (final e in exercises) _exerciseJson(e)],
    };

List<Map<String, dynamic>> _chineseToneChapters() {
  final all = _buildChineseTones();
  return [
    _chapterPayload('zht-pairs', '四声对立与人称', '妈麻马骂…是', all.sublist(0, 9)),
    _chapterPayload('zht-numbers', '身份与数字调', '叫…人', all.sublist(9, 18)),
    _chapterPayload('zht-daily', '物品与请求调', '书…吃', all.sublist(18)),
  ];
}

List<Map<String, dynamic>> _chineseCharacterChapters() {
  final all = _buildChineseCharacters();
  // 每词两题：前 10 词 / 中 10 词 / 后 5 词
  return [
    _chapterPayload('zhc-greet', '问候与身份', '妈…他', all.sublist(0, 20)),
    _chapterPayload('zhc-count', '数字与物品', '一…喝', all.sublist(20, 40)),
    _chapterPayload('zhc-request', '请求与饮食', '想…吃', all.sublist(40)),
  ];
}

List<Map<String, dynamic>> _sanskritLetterChapters() {
  // 元音 10 + 辅音 10 + 音节 30 = 50
  final all = _buildSanskritLetters();
  return [
    _chapterPayload('sal-vowels', '独立元音', 'अ…औ', all.sublist(0, 10)),
    _chapterPayload('sal-base', '辅音基字', 'क…स', all.sublist(10, 20)),
    _chapterPayload('sal-syllables', '元音符号拼读', 'का…सी', all.sublist(20)),
  ];
}

List<Map<String, dynamic>> _sanskritVowelChapters() {
  final all = _buildSanskritVowels();
  return [
    _chapterPayload('sav-a', 'a/ā 对立词', 'mama…nata', all.sublist(0, 16)),
    _chapterPayload('sav-i', '更多长短对立', 'tata…bina', all.sublist(16)),
  ];
}

List<Map<String, dynamic>> _sanskritYogaChapters() {
  final all = _buildSanskritYoga(_saYogaTerms);
  var idOffset = all.length;

  Map<String, dynamic> newChapter(
    String id,
    String title,
    String subtitle,
    List<_YogaTerm> terms,
  ) {
    final exercises = _buildSanskritYoga(terms, idOffset: idOffset);
    idOffset += exercises.length;
    return _chapterPayload(id, title, subtitle, exercises);
  }

  return [
    _chapterPayload(
      'syg-core',
      '问候与核心',
      'namaste…prāṇāyāma',
      all.sublist(0, 20),
    ),
    _chapterPayload('syg-mind', '呼吸与心法', 'śvāsa…chakra', all.sublist(20, 40)),
    _chapterPayload(
      'syg-asanas',
      '站姿与地面式',
      'sūrya namaskāra…matsyāsana',
      all.sublist(40, 60),
    ),
    _chapterPayload(
      'syg-path',
      '哲思与礼敬',
      'sukhāsana…namaskāra',
      all.sublist(60),
    ),
    newChapter('syg-more-asanas', '常见体式', '下犬式、幻椅式、半月式', _saYogaMoreAsanas),
    newChapter('syg-breath', '呼吸与调息', '吸气、呼气、屏息', _saYogaBreath),
    newChapter('syg-classroom', '方向与身体部位', '左右、手脚、膝与面部', _saYogaClassroom),
  ];
}

List<Map<String, dynamic>> _englishYogaChapters() {
  // terms 40*2=80, cues 16*2=32 → 112
  final all = _buildEnglishYoga();
  return [
    _chapterPayload('eyg-core', '核心术语', '合十到调息', all.sublist(0, 20)),
    _chapterPayload('eyg-practice', '练习概念', '上师到脉轮', all.sublist(20, 40)),
    _chapterPayload('eyg-poses', '体式英文名', '拜日到英雄坐', all.sublist(40, 80)),
    _chapterPayload(
      'eyg-cues-body',
      '呼吸与体态指令',
      '吸气到闭眼',
      all.sublist(80, 96),
    ),
    _chapterPayload(
      'eyg-cues-flow',
      '动作与课堂指令',
      '盘腿到开始',
      all.sublist(96),
    ),
  ];
}

/// 生成 6 个题库，返回 {路径: 内容}；write 为 true 时同时写盘。
Map<String, String> generateLanguagePractice({bool write = true}) {
  final banks = <SkillPracticeKind, List<Map<String, dynamic>>>{
    SkillPracticeKind.chineseTones: _chineseToneChapters(),
    SkillPracticeKind.chineseCharacters: _chineseCharacterChapters(),
    SkillPracticeKind.sanskritLetters: _sanskritLetterChapters(),
    SkillPracticeKind.sanskritVowels: _sanskritVowelChapters(),
    SkillPracticeKind.sanskritYoga: _sanskritYogaChapters(),
    SkillPracticeKind.englishYoga: _englishYogaChapters(),
  };
  final out = <String, String>{};
  for (final entry in banks.entries) {
    final payload = {
      'skill': entry.key.name,
      'title': entry.key.title,
      'chapters': entry.value,
    };
    final content = '${const JsonEncoder.withIndent('  ').convert(payload)}\n';
    final path = 'assets/practice/${entry.key.name}.json';
    if (write) {
      File(path).writeAsStringSync(content);
    }
    out[path] = content;
  }
  return out;
}

void main() {
  final out = generateLanguagePractice();
  for (final entry in out.entries) {
    final count = RegExp(r'"id"').allMatches(entry.value).length;
    stdout.writeln('${entry.key}: $count 题');
  }
}
